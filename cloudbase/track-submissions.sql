-- DriveTrack 用户赛道投稿 / 审核表（腾讯 CloudBase PG 模式）
--
-- 用法：控制台 → 数据库 → SQL 编辑器，把全文粘贴执行。
-- 全部语句可重复执行（IF NOT EXISTS / DROP POLICY IF EXISTS）。
-- 配套客户端代码：lib/cloud_service.dart 的投稿方法 +
-- lib/cloud_track_submission.dart 的传输实现。
--
-- 权限模型（关键）：
--   * 任何登录用户都能插入自己的投稿（owner = auth.uid()）；
--   * 用户只能读自己的投稿，不能改（提交后不可篡改状态）；
--   * 只有 track_submission_reviewers 表里的运营能读全部并改审核状态。
-- 权限全部由 RLS 在服务端判定——客户端不带 owner 过滤只是查询习惯，
-- 不算权限；绝不靠 App 里藏一个“管理员开关”当防线。

-- ============================================================
-- 1. 运营白名单表：一行一个运营账号的 user_id
-- ============================================================
CREATE TABLE IF NOT EXISTS public.track_submission_reviewers (
  user_id varchar(64) PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- 这张表只存 uid，不含隐私；不启用 RLS，供上面/下面的策略子查询直接读。
GRANT SELECT ON public.track_submission_reviewers TO anon, authenticated;

-- 把运营账号加进白名单：先在 APP「我的 → 账号」复制 user id，再执行：
-- INSERT INTO public.track_submission_reviewers (user_id)
-- VALUES ('<你的 user id>') ON CONFLICT DO NOTHING;

-- ============================================================
-- 2. 投稿表：payload 存完整 TrackSubmission JSON（含实测几何）
-- ============================================================
CREATE TABLE IF NOT EXISTS public.track_submissions (
  id varchar(64) PRIMARY KEY,
  owner varchar(64) NOT NULL DEFAULT auth.uid(),
  payload jsonb NOT NULL,
  status varchar(16) NOT NULL DEFAULT 'pending',
  submitted_at bigint NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS track_submissions_owner_submitted_idx
  ON public.track_submissions (owner, submitted_at DESC);
CREATE INDEX IF NOT EXISTS track_submissions_status_submitted_idx
  ON public.track_submissions (status, submitted_at DESC);

ALTER TABLE public.track_submissions ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE ON public.track_submissions TO anon, authenticated;

-- 用户读自己的；reviewer 读全部。
DROP POLICY IF EXISTS track_submissions_select ON public.track_submissions;
CREATE POLICY track_submissions_select ON public.track_submissions
  FOR SELECT TO anon, authenticated
  USING (
    owner = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.track_submission_reviewers r
      WHERE r.user_id = auth.uid()
    )
  );

-- 只能插入自己的行；伪造 owner 会被直接拒绝。
DROP POLICY IF EXISTS track_submissions_insert ON public.track_submissions;
CREATE POLICY track_submissions_insert ON public.track_submissions
  FOR INSERT TO anon, authenticated
  WITH CHECK (owner = auth.uid());

-- 只有 reviewer 能改审核状态；用户提交后不可自行改成“已通过”。
DROP POLICY IF EXISTS track_submissions_review_update ON public.track_submissions;
CREATE POLICY track_submissions_review_update ON public.track_submissions
  FOR UPDATE TO anon, authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.track_submission_reviewers r
      WHERE r.user_id = auth.uid()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.track_submission_reviewers r
      WHERE r.user_id = auth.uid()
    )
  );

-- 审核更新时间自动维护（客户端不传 updated_at）。
CREATE OR REPLACE FUNCTION public.touch_track_submission_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS track_submissions_touch_updated
  ON public.track_submissions;
CREATE TRIGGER track_submissions_touch_updated
  BEFORE UPDATE ON public.track_submissions
  FOR EACH ROW EXECUTE FUNCTION public.touch_track_submission_updated_at();
