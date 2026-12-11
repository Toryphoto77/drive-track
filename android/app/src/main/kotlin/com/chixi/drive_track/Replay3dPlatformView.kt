package com.chixi.drive_track

import android.content.Context
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.Matrix
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * 第二阶段：Android 原生 GPU 真 3D 赛道回放。
 *
 * 用 GLES2 直接渲染：实测轨迹构建带高程的路带网格，车身是真正的三维盒子，
 * 有透视、面法线光照和镜头缓动。与原 CustomPainter 伪 3D 完全独立——
 * Dart 侧传本地米坐标 + 海拔 + 速度 + 相机参数，原生只负责画，不改任何数据。
 *
 * 不引入任何第三方 3D SDK / 地图瓦片 / 模型资源，无新增授权义务；
 * 场景只用用户自己的轨迹，地形是示意，不画建筑/国界。
 */
class Replay3dViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        Replay3dPlatformView(context, messenger, viewId)
}

class Replay3dPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
) : PlatformView, MethodChannel.MethodCallHandler {
    private val surfaceView = SurfaceView(context)
    private val channel = MethodChannel(messenger, "drivetrack/replay3d_view/$viewId")
    private var renderer: ReplayRenderer? = null

    init {
        channel.setMethodCallHandler(this)
        surfaceView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                renderer = ReplayRenderer(holder).also { it.start() }
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                renderer?.resize(width, height)
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                renderer?.stop()
                renderer = null
            }
        })
    }

    override fun getView() = surfaceView

    override fun dispose() {
        channel.setMethodCallHandler(null)
        renderer?.stop()
        renderer = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setTrack" -> {
                @Suppress("UNCHECKED_CAST")
                val raw = call.argument<List<Double>>("points") ?: emptyList()
                renderer?.setTrack(raw)
                result.success(null)
            }
            "setProgress" -> {
                renderer?.setProgress(call.argument<Double>("pos") ?: 0.0)
                result.success(null)
            }
            "setCamera" -> {
                renderer?.setCamera(
                    call.argument<String>("mode") ?: "chase",
                    call.argument<Double>("yaw") ?: 0.0,
                    call.argument<Double>("pitch") ?: 46.0,
                    call.argument<Double>("zoom") ?: 1.0,
                )
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}

private class ReplayRenderer(private val holder: SurfaceHolder) {
    @Volatile private var running = true
    private var thread: Thread? = null

    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var aPos = 0
    private var aNormal = 0
    private var aColor = 0
    private var uMvp = 0

    @Volatile private var width = 1
    @Volatile private var height = 1

    private var points = FloatArray(0) // x, y(north), elevation, speed per sample
    private var roadVertices = FloatArray(0) // pos3 + normal3 + color3
    private var roadVertexCount = 0
    private var roadBuffer = 0
    private var carBuffer = 0
    private var roadDirty = true
    private var carDirty = true
    @Volatile private var progress = 0.0
    @Volatile private var cameraMode = "chase"
    @Volatile private var cameraYaw = 0.0
    @Volatile private var cameraPitch = 46.0
    @Volatile private var cameraZoom = 1.0

    private var eye = floatArrayOf(0f, 20f, -20f)
    private var target = floatArrayOf(0f, 0f, 0f)

    private val viewProj = FloatArray(16)
    private val projection = FloatArray(16)
    private val view = FloatArray(16)
    private val model = FloatArray(16)
    private val mvp = FloatArray(16)

    fun start() {
        running = true
        thread = Thread { renderLoop() }.also { it.start() }
    }

    fun stop() {
        running = false
        try {
            thread?.join(500)
        } catch (_: InterruptedException) {
        }
        thread = null
        releaseGl()
    }

    fun resize(w: Int, h: Int) {
        width = max(1, w)
        height = max(1, h)
    }

    @Synchronized
    fun setTrack(raw: List<Double>) {
        val n = raw.size / 4
        if (n < 2) {
            points = FloatArray(0)
            roadVertices = FloatArray(0)
            roadVertexCount = 0
            roadDirty = true
            return
        }
        val p = FloatArray(n * 4)
        for (i in 0 until n) {
            p[i * 4] = raw[i * 4].toFloat()
            p[i * 4 + 1] = raw[i * 4 + 1].toFloat()
            p[i * 4 + 2] = raw[i * 4 + 2].toFloat()
            p[i * 4 + 3] = raw[i * 4 + 3].toFloat()
        }
        points = p
        roadVertices = buildRoad(p)
        roadVertexCount = roadVertices.size / 9
        roadDirty = true
    }

    fun setProgress(pos: Double) {
        progress = pos
    }

    fun setCamera(mode: String, yaw: Double, pitch: Double, zoom: Double) {
        cameraMode = mode
        cameraYaw = yaw
        cameraPitch = pitch
        cameraZoom = zoom
    }

    private fun buildRoad(p: FloatArray): FloatArray {
        val n = p.size / 4
        var minK = Float.MAX_VALUE
        var maxK = -Float.MAX_VALUE
        for (i in 0 until n) {
            val k = p[i * 4 + 3]
            if (k.isFinite()) {
                minK = min(minK, k)
                maxK = max(maxK, k)
            }
        }
        if (!minK.isFinite()) {
            minK = 0f
            maxK = 1f
        }
        val span = max(1f, maxK - minK)
        val out = ArrayList<Float>((n - 1) * 54)
        val halfWidth = 5.5f
        for (i in 1 until n) {
            val x0 = p[(i - 1) * 4]
            val z0 = p[(i - 1) * 4 + 1]
            val e0 = p[(i - 1) * 4 + 2] * 2.2f
            val x1 = p[i * 4]
            val z1 = p[i * 4 + 1]
            val e1 = p[i * 4 + 2] * 2.2f
            val dx = x1 - x0
            val dz = z1 - z0
            val len = sqrt(dx * dx + dz * dz)
            if (len < 1e-4f) continue
            val nx = -dz / len * halfWidth
            val nz = dx / len * halfWidth
            val k = (p[i * 4 + 3] - minK) / span
            val color = speedColor(k.coerceIn(0f, 1f))
            val a = floatArrayOf(x0 - nx, e0, z0 - nz)
            val b = floatArrayOf(x0 + nx, e0, z0 + nz)
            val c = floatArrayOf(x1 + nx, e1, z1 + nz)
            val d = floatArrayOf(x1 - nx, e1, z1 - nz)
            addTri(out, a, d, c, color)
            addTri(out, a, c, b, color)
        }
        val result = FloatArray(out.size)
        for (i in out.indices) result[i] = out[i]
        return result
    }

    private fun speedColor(t: Float): FloatArray {
        val stops = arrayOf(
            floatArrayOf(0.15f, 0.45f, 0.95f),
            floatArrayOf(0.13f, 0.78f, 0.35f),
            floatArrayOf(0.98f, 0.80f, 0.08f),
            floatArrayOf(0.92f, 0.12f, 0.08f),
        )
        val scaled = t * (stops.size - 1)
        val i = min(stops.size - 2, scaled.toInt())
        val f = scaled - i
        return floatArrayOf(
            stops[i][0] + (stops[i + 1][0] - stops[i][0]) * f,
            stops[i][1] + (stops[i + 1][1] - stops[i][1]) * f,
            stops[i][2] + (stops[i + 1][2] - stops[i][2]) * f,
        )
    }

    private fun addTri(
        out: ArrayList<Float>,
        a: FloatArray,
        b: FloatArray,
        c: FloatArray,
        color: FloatArray,
    ) {
        for (v in arrayOf(a, b, c)) {
            out.add(v[0]); out.add(v[1]); out.add(v[2])
            out.add(0f); out.add(1f); out.add(0f)
            out.add(color[0]); out.add(color[1]); out.add(color[2])
        }
    }

    private fun renderLoop() {
        if (!initGl()) return
        while (running) {
            if (EGL14.eglMakeCurrent(display, eglSurface, eglSurface, eglContext)) {
                drawFrame()
                EGL14.eglSwapBuffers(display, eglSurface)
            }
            try {
                Thread.sleep(16)
            } catch (_: InterruptedException) {
                break
            }
        }
        releaseGl()
    }

    private fun initGl(): Boolean {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display == EGL14.EGL_NO_DISPLAY) return false
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) return false
        val attrs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val num = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attrs, 0, configs, 0, 1, num, 0) || num[0] == 0) {
            return false
        }
        eglContext = EGL14.eglCreateContext(
            display,
            configs[0],
            EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE),
            0,
        )
        val surface: Surface = holder.surface
        eglSurface = EGL14.eglCreateWindowSurface(
            display,
            configs[0],
            surface,
            intArrayOf(EGL14.EGL_NONE),
            0,
        )
        if (eglSurface == EGL14.EGL_NO_SURFACE) return false
        EGL14.eglMakeCurrent(display, eglSurface, eglSurface, eglContext)
        program = createProgram()
        aPos = GLES20.glGetAttribLocation(program, "aPos")
        aNormal = GLES20.glGetAttribLocation(program, "aNormal")
        aColor = GLES20.glGetAttribLocation(program, "aColor")
        uMvp = GLES20.glGetUniformLocation(program, "uMVP")
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        return true
    }

    private fun releaseGl() {
        if (display != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(
                display,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT,
            )
            if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, eglSurface)
            if (eglContext != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, eglContext)
            EGL14.eglTerminate(display)
        }
        display = EGL14.EGL_NO_DISPLAY
        eglContext = EGL14.EGL_NO_CONTEXT
        eglSurface = EGL14.EGL_NO_SURFACE
    }

    private fun createProgram(): Int {
        val vs = """
            attribute vec3 aPos;
            attribute vec3 aNormal;
            attribute vec3 aColor;
            uniform mat4 uMVP;
            varying vec3 vColor;
            varying float vLight;
            void main() {
                gl_Position = uMVP * vec4(aPos, 1.0);
                vLight = 0.62 + 0.38 * max(dot(normalize(aNormal), normalize(vec3(0.4, 1.0, 0.25))), 0.0);
                vColor = aColor;
            }
        """.trimIndent()
        val fs = """
            precision mediump float;
            varying vec3 vColor;
            varying float vLight;
            void main() {
                gl_FragColor = vec4(vColor * vLight, 1.0);
            }
        """.trimIndent()
        fun compile(type: Int, src: String): Int {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, src)
            GLES20.glCompileShader(shader)
            return shader
        }
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, compile(GLES20.GL_VERTEX_SHADER, vs))
        GLES20.glAttachShader(p, compile(GLES20.GL_FRAGMENT_SHADER, fs))
        GLES20.glLinkProgram(p)
        GLES20.glUseProgram(p)
        return p
    }

    private fun interpolatedCar(): FloatArray {
        val n = points.size / 4
        if (n < 2) return floatArrayOf(0f, 0f, 0f, 0f)
        val p = progress.coerceIn(0.0, (n - 1).toDouble())
        val i = p.toInt()
        val j = min(n - 1, i + 1)
        val t = (p - i).toFloat()
        return floatArrayOf(
            points[i * 4] + (points[j * 4] - points[i * 4]) * t,
            points[i * 4 + 1] + (points[j * 4 + 1] - points[i * 4 + 1]) * t,
            points[i * 4 + 2] + (points[j * 4 + 2] - points[i * 4 + 2]) * t,
            atan2(
                points[j * 4] - points[i * 4],
                points[j * 4 + 1] - points[i * 4 + 1],
            ),
        )
    }

    private fun updateCamera(car: FloatArray) {
        val fwdX = sin(cameraYaw).toFloat()
        val fwdZ = cos(cameraYaw).toFloat()
        val dist = when (cameraMode) {
            "drone" -> 26f / cameraZoom.toFloat()
            "side" -> 16f / cameraZoom.toFloat()
            "overview" -> 80f
            else -> 15f / cameraZoom.toFloat()
        }
        val up = when (cameraMode) {
            "drone" -> 30f
            "overview" -> 150f
            "side" -> 9f
            else -> 7f
        }
        val desiredEye: FloatArray
        val desiredTarget: FloatArray
        if (cameraMode == "side") {
            desiredEye = floatArrayOf(
                car[0] + fwdZ * dist + fwdX * 4f,
                car[2] * 2.2f + up,
                car[1] - fwdX * dist + fwdZ * 4f,
            )
            desiredTarget = floatArrayOf(car[0], car[2] * 2.2f + 1f, car[1])
        } else if (cameraMode == "overview") {
            desiredEye = floatArrayOf(car[0], car[2] * 2.2f + up, car[1] - 40f)
            desiredTarget = floatArrayOf(car[0], car[2] * 2.2f, car[1])
        } else {
            desiredEye = floatArrayOf(
                car[0] - fwdX * dist,
                car[2] * 2.2f + up,
                car[1] - fwdZ * dist,
            )
            desiredTarget = floatArrayOf(
                car[0] + fwdX * 28f,
                car[2] * 2.2f + 1f,
                car[1] + fwdZ * 28f,
            )
        }
        for (k in 0..2) {
            eye[k] += (desiredEye[k] - eye[k]) * 0.12f
            target[k] += (desiredTarget[k] - target[k]) * 0.12f
        }
    }

    private fun drawFrame() {
        GLES20.glViewport(0, 0, width, height)
        GLES20.glClearColor(0.04f, 0.06f, 0.09f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
        GLES20.glUseProgram(program)

        val car = interpolatedCar()
        updateCamera(car)
        Matrix.perspectiveM(projection, 0, 58f, width.toFloat() / height, 0.5f, 4000f)
        Matrix.setLookAtM(
            view, 0,
            eye[0], eye[1], eye[2],
            target[0], target[1], target[2],
            0f, 1f, 0f,
        )
        Matrix.multiplyMM(viewProj, 0, projection, 0, view, 0)

        if (roadVertexCount > 0) {
            Matrix.setIdentityM(model, 0)
            Matrix.multiplyMM(mvp, 0, viewProj, 0, model, 0)
            roadBuffer = drawBuffer(roadBuffer, roadVertices, roadVertexCount, roadDirty)
            roadDirty = false
        }
        drawCar(car)
    }

    private fun drawCar(car: FloatArray) {
        val w = 1.9f
        val h = 1.3f
        val len = 4.4f
        val body = speedColor(0.85f)
        val verts = ArrayList<Float>(36 * 9)
        fun box(cx: Float, cy: Float, cz: Float, hw: Float, hh: Float, hl: Float, col: FloatArray) {
            fun face(a: FloatArray, b: FloatArray, c: FloatArray, d: FloatArray, n: FloatArray) {
                for (v in arrayOf(a, b, c, a, c, d)) {
                    verts.add(v[0]); verts.add(v[1]); verts.add(v[2])
                    verts.add(n[0]); verts.add(n[1]); verts.add(n[2])
                    verts.add(col[0]); verts.add(col[1]); verts.add(col[2])
                }
            }
            val x0 = cx - hw; val x1 = cx + hw
            val y0 = cy - hh; val y1 = cy + hh
            val z0 = cz - hl; val z1 = cz + hl
            face(floatArrayOf(x0,y0,z1), floatArrayOf(x1,y0,z1), floatArrayOf(x1,y1,z1), floatArrayOf(x0,y1,z1), floatArrayOf(0f,0f,1f))
            face(floatArrayOf(x1,y0,z0), floatArrayOf(x0,y0,z0), floatArrayOf(x0,y1,z0), floatArrayOf(x1,y1,z0), floatArrayOf(0f,0f,-1f))
            face(floatArrayOf(x1,y0,z1), floatArrayOf(x1,y0,z0), floatArrayOf(x1,y1,z0), floatArrayOf(x1,y1,z1), floatArrayOf(1f,0f,0f))
            face(floatArrayOf(x0,y0,z0), floatArrayOf(x0,y0,z1), floatArrayOf(x0,y1,z1), floatArrayOf(x0,y1,z0), floatArrayOf(-1f,0f,0f))
            face(floatArrayOf(x0,y1,z1), floatArrayOf(x1,y1,z1), floatArrayOf(x1,y1,z0), floatArrayOf(x0,y1,z0), floatArrayOf(0f,1f,0f))
            face(floatArrayOf(x0,y0,z0), floatArrayOf(x1,y0,z0), floatArrayOf(x1,y0,z1), floatArrayOf(x0,y0,z1), floatArrayOf(0f,-1f,0f))
        }
        box(0f, 0f, 0f, w / 2, h / 2, len / 2, body)
        box(0f, h, -0.2f, w * 0.36f, h * 0.5f, len * 0.26f, floatArrayOf(0.28f, 0.42f, 0.55f))

        val arr = FloatArray(verts.size)
        for (i in verts.indices) arr[i] = verts[i]
        Matrix.setIdentityM(model, 0)
        Matrix.translateM(model, 0, car[0], car[2] * 2.2f + h + 0.1f, car[1])
        Matrix.rotateM(model, 0, (car[3] * 180 / Math.PI).toFloat(), 0f, 1f, 0f)
        Matrix.multiplyMM(mvp, 0, viewProj, 0, model, 0)
        carBuffer = drawBuffer(carBuffer, arr, arr.size / 9, carDirty)
        carDirty = false
    }

    private fun drawBuffer(id: Int, data: FloatArray, count: Int, dirty: Boolean): Int {
        var bufferId = id
        if (bufferId == 0) {
            val ids = IntArray(1)
            GLES20.glGenBuffers(1, ids, 0)
            bufferId = ids[0]
        }
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, bufferId)
        if (dirty) {
            val bb = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder())
            val buf: FloatBuffer = bb.asFloatBuffer()
            buf.put(data)
            buf.position(0)
            GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, buf, GLES20.GL_STATIC_DRAW)
        }
        GLES20.glVertexAttribPointer(aPos, 3, GLES20.GL_FLOAT, false, 36, 0)
        GLES20.glEnableVertexAttribArray(aPos)
        GLES20.glVertexAttribPointer(aNormal, 3, GLES20.GL_FLOAT, false, 36, 12)
        GLES20.glEnableVertexAttribArray(aNormal)
        GLES20.glVertexAttribPointer(aColor, 3, GLES20.GL_FLOAT, false, 36, 24)
        GLES20.glEnableVertexAttribArray(aColor)
        GLES20.glUniformMatrix4fv(uMvp, 1, false, mvp, 0)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, count)
        return bufferId
    }
}
