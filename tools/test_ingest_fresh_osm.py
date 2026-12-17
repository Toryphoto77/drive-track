#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ingest_fresh_osm.py 纯函数离线测试（不联网）。"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ingest_fresh_osm as I


class TestFresh(unittest.TestCase):
    def test_is_fresh(self):
        self.assertTrue(I.is_fresh('2026-11-24T08:00:00Z'))
        self.assertTrue(I.is_fresh('2025-01-01'))
        self.assertFalse(I.is_fresh('2024-12-31'))
        self.assertFalse(I.is_fresh(''))

    def test_rough_country(self):
        self.assertEqual(I.rough_country(34.0, 133.0), '日本')       # 日本
        self.assertEqual(I.rough_country(37.5, 127.0), '韩国')       # 韩国
        self.assertEqual(I.rough_country(55.0, 92.0), '俄罗斯')      # 俄罗斯
        self.assertEqual(I.rough_country(43.2, 76.9), '中亚')        # 哈萨克
        self.assertEqual(I.rough_country(20.9, 105.8), '东南亚')     # 越南
        self.assertEqual(I.rough_country(23.5, 120.5), '中国台湾')   # 中国台湾
        self.assertEqual(I.rough_country(22.3, 114.1), '中国香港')   # 中国香港
        self.assertEqual(I.rough_country(26.4, 127.8), '日本')       # 冲绳
        self.assertEqual(I.rough_country(28.7, 77.4), '南亚')        # 印度
        self.assertEqual(I.rough_country(22.3, 113.5), '中国')       # 逆地理失败但境内


class TestReverseGeocodeParse(unittest.TestCase):
    def test_regeo_injection(self):
        # 注入 urlopen，验证境外返回空 country、境内返回中国
        import json, io
        class Resp:
            def __init__(self, obj): self._b = json.dumps(obj).encode()
            def __enter__(self): return self
            def __exit__(self, *a): pass
            def read(self): return self._b
        cn = {'regeocode': {'addressComponent': {'country': '中国', 'province': '广东省'},
                            'formatted_address': '广东省广州市某赛车场', 'Poi': [{'name': '某赛车场'}]}}
        out = {'regeocode': {'addressComponent': {}, 'formatted_address': '', 'Poi': []}}
        def fake(url, timeout=None):
            return Resp(cn if 'location' in url and '113' in url else out)
        self.assertEqual(I.reverse_geocode(23.1, 113.3, 'k', urlopen=fake)[0], '中国')
        self.assertEqual(I.reverse_geocode(35.6, 139.7, 'k', urlopen=fake)[0], '')


if __name__ == '__main__':
    unittest.main(verbosity=2)
