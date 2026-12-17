#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""refresh_osm_packages.py 纯函数离线测试（不联网）。"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import refresh_osm_packages as R


def ring(lat, lon, d=0.01, n=12):
    import math
    return [{'lat': lat + d*math.sin(2*math.pi*i/n),
             'lon': lon + d*math.cos(2*math.pi*i/n)} for i in range(n)] + [
               {'lat': lat, 'lon': lon + d}]


class TestRefresh(unittest.TestCase):
    def test_is_recent(self):
        self.assertTrue(R.is_recent('2026-11-24T08:00:00Z'))
        self.assertTrue(R.is_recent('2025-01-01'))
        self.assertFalse(R.is_recent('2024-12-31'))
        self.assertFalse(R.is_recent(''))

    def test_should_refresh(self):
        base = {'id': 'motor_osm_123', 'source': 'osm', 'version': 1}
        ok, _ = R.should_refresh(base, '2026-01-01')
        self.assertTrue(ok)
        ok, _ = R.should_refresh(base, '2020-01-01')
        self.assertFalse(ok)  # 非近期
        ok, _ = R.should_refresh(dict(base, source='community'), '2026-01-01')
        self.assertFalse(ok)  # 非osm来源
        ok, _ = R.should_refresh(dict(base, userModified=True), '2026-01-01')
        self.assertFalse(ok)  # 用户改过
        ok, _ = R.should_refresh(dict(base, id='zhuhai'), '2026-01-01')
        self.assertFalse(ok)  # 官方包不碰

    def test_avg_deviation(self):
        a = ring(30.0, 120.0)
        self.assertLess(R.avg_deviation(a, a), 1)          # 相同->0
        b = ring(30.05, 120.0)                              # 约5.5km外
        self.assertGreater(R.avg_deviation(a, b), 1000)

    def test_refresh_package_no_geo(self):
        g = ring(30.0, 120.0)
        pkg = {'id': 'motor_osm_1', 'version': 1, 'source': 'osm',
               'centerline': g, 'lengthM': 1000, 'start': g[0], 'finish': g[0],
               'verificationNote': '原始'}
        new, gc = R.refresh_package(pkg, g, '2026-03-01T00:00:00Z')
        self.assertFalse(gc)
        self.assertEqual(new['version'], 2)
        self.assertEqual(new['osmTimestamp'], '2026-03-01')
        self.assertIn('2026-03-01', new['verificationNote'])
        self.assertEqual(pkg['version'], 1)  # 原包未被改（深拷贝）

    def test_refresh_package_geo_change(self):
        a = ring(30.0, 120.0)
        b = ring(30.001, 120.0)  # 约110m外 -> 超15m阈值
        pkg = {'id': 'kart_osm_2', 'version': 3, 'source': 'osm',
               'centerline': a, 'lengthM': 500, 'start': a[0], 'finish': a[0],
               'verificationNote': ''}
        new, gc = R.refresh_package(pkg, b, '2026-05-05T00:00:00Z')
        self.assertTrue(gc)
        self.assertEqual(new['version'], 4)
        self.assertNotEqual(new['centerline'][0]['lat'], a[0]['lat'])
        self.assertIn('中心线按 OSM 更新', new['verificationNote'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
