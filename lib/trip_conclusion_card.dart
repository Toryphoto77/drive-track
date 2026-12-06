import 'package:flutter/material.dart';

import 'card_style.dart';
import 'models.dart';
import 'trip_metrics.dart';

/// 行程详情首屏结论卡：先说结论（评分 / 关键数字 / 主要扣分 / 一条改进），
/// 再往下才是详情页原有模块。只读 Trip，不请求网络、不改评分。
class TripConclusionCard extends StatelessWidget {
  final Trip trip;

  /// 与同模式上一条行程的评分差（正 = 提升）；null 表示没有参照。
  final double? scoreTrend;

  const TripConclusionCard({super.key, required this.trip, this.scoreTrend});

  Color _scoreColor(double score) {
    if (score >= 85) return const Color(0xFF22C55E);
    if (score >= 70) return const Color(0xFFF59E0B);
    return const Color(0xFFEF4444);
  }

  @override
  Widget build(BuildContext context) {
    final reasons = trip.scoreReasons.take(2).toList();
    final suggestions = scoreSuggestions(trip.subScores).take(1).toList();
    final moving = trip.movingAverageSpeedKmh;
    final overall = trip.overallAverageSpeedKmh;
    final trend = scoreTrend;
    final trendText = trend == null
        ? null
        : trend >= 0
        ? '较上次 +${trend.toStringAsFixed(0)}'
        : '较上次 ${trend.toStringAsFixed(0)}';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: CardStyle.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: CardStyle.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                trip.score <= 0 ? '—' : trip.score.toStringAsFixed(0),
                style: TextStyle(
                  fontSize: 42,
                  height: 1,
                  fontWeight: FontWeight.bold,
                  color: _scoreColor(trip.score),
                ),
              ),
              const SizedBox(width: 8),
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text('驾驶评分',
                  style: TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
              const Spacer(),
              if (trendText != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (trend ?? 0) >= 0
                        ? Colors.green.withValues(alpha: 0.12)
                        : Colors.red.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    trendText,
                    style: TextStyle(
                      fontSize: 11,
                      color: (trend ?? 0) >= 0
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFEF4444),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '${(trip.distanceM / 1000).toStringAsFixed(2)} km · '
            '${trip.durationMs ~/ 60000} 分钟 · '
            '${moving == null ? '行驶均速 —' : '行驶均速 ${moving.toStringAsFixed(0)} km/h'} · '
            '${overall == null ? '总均速 —' : '总均速 ${overall.toStringAsFixed(0)} km/h'}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          if (reasons.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final r in reasons)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      r,
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.lightbulb_outline,
                  size: 14,
                  color: Colors.white54,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    suggestions.first,
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 行程结束/详情的数据质量卡：推算段、低精度、断点、缺海拔。
class TripQualityCard extends StatelessWidget {
  final TripQualityReport report;

  const TripQualityCard({super.key, required this.report});

  @override
  Widget build(BuildContext context) {
    if (report.notes.isEmpty) {
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.green.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.green.withValues(alpha: 0.25)),
        ),
        child: const Row(
          children: [
            Icon(Icons.verified, size: 16, color: Colors.green),
            SizedBox(width: 8),
            Expanded(
              child: Text('数据质量良好：全部为实测点，无长断点',
                style: TextStyle(color: Colors.green, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }
    final poor = report.level == TripQualityLevel.poor;
    final color = poor ? Colors.redAccent : Colors.orangeAccent;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                poor ? '数据质量提示' : '数据质量说明',
                style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final n in report.notes)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '· $n',
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}
