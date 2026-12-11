import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'maintenance.dart';

/// 维护与能耗闭环：按累计里程提醒保养 / 轮胎 / 年检，展示油耗与电耗
/// （实测 / 车辆 / 用户设定，带依据标签）。所有基准存本机，不联网。
class MaintenancePage extends StatefulWidget {
  final double odometerKm;
  final double? fuelLPer100Km;
  final double? fuelPricePerLiter;
  final double? kwhPer100Km;
  final double? lastServiceOdometerKm;
  final double? lastTireChangeOdometerKm;
  final double? lastBrakeChangeOdometerKm;
  final String lastInspectionDate;
  final Future<void> Function({
    double? lastServiceOdometerKm,
    double? lastTireChangeOdometerKm,
    double? lastBrakeChangeOdometerKm,
    String? lastInspectionDate,
    double? kwhPer100Km,
  })
  onSave;

  const MaintenancePage({
    super.key,
    required this.odometerKm,
    required this.fuelLPer100Km,
    required this.fuelPricePerLiter,
    required this.kwhPer100Km,
    required this.lastServiceOdometerKm,
    required this.lastTireChangeOdometerKm,
    this.lastBrakeChangeOdometerKm,
    required this.lastInspectionDate,
    required this.onSave,
  });

  @override
  State<MaintenancePage> createState() => _MaintenancePageState();
}

class _MaintenancePageState extends State<MaintenancePage> {
  late double? _service = widget.lastServiceOdometerKm;
  late double? _tires = widget.lastTireChangeOdometerKm;
  late double? _brakes = widget.lastBrakeChangeOdometerKm;
  late String _inspection = widget.lastInspectionDate;
  late double? _kwh = widget.kwhPer100Km;

  MaintenanceReport get _report => evaluateMaintenance(
    kmSinceService: kmSince(widget.odometerKm, _service),
    kmSinceTires: kmSince(widget.odometerKm, _tires),
    kmSinceBrakes: kmSince(widget.odometerKm, _brakes),
    lastInspection: DateTime.tryParse(_inspection),
    now: DateTime.now(),
  );

  Future<void> _save() async {
    await widget.onSave(
      lastServiceOdometerKm: _service,
      lastTireChangeOdometerKm: _tires,
      lastBrakeChangeOdometerKm: _brakes,
      lastInspectionDate: _inspection,
      kwhPer100Km: _kwh,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final report = _report;
    return Scaffold(
      appBar: DtAppBar(title: Text(s.t('维护与能耗', 'Service & energy'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.t('维护提醒', 'Maintenance'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Text(
                      '${s.t('累计', 'Odometer')} ${widget.odometerKm.toStringAsFixed(1)} km',
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final st in report.statuses)
                  _maintenanceRow(s, st, onUseCurrent: () {
                    setState(() {
                      if (st.item == MaintenanceItem.service) {
                        _service = widget.odometerKm;
                      } else if (st.item == MaintenanceItem.tires) {
                        _tires = widget.odometerKm;
                      } else if (st.item == MaintenanceItem.brakes) {
                        _brakes = widget.odometerKm;
                      }
                    });
                    _save();
                  }),
                if (report.hasAttention)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      s.t(
                        '有项目临近或到期，建议尽快处理。',
                        'One or more items are due or near due.',
                      ),
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t('能耗', 'Energy'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                _energyRow(
                  s,
                  label: s.t('油耗', 'Fuel'),
                  value: widget.fuelLPer100Km == null
                      ? s.t('未设置', 'Not set')
                      : '${widget.fuelLPer100Km!.toStringAsFixed(1)} L/100km',
                  basis: widget.fuelLPer100Km == null
                      ? EnergyBasis.none
                      : EnergyBasis.userSetting,
                ),
                _energyRow(
                  s,
                  label: s.t('电耗', 'Electric'),
                  value: _kwh == null
                      ? s.t('未设置', 'Not set')
                      : '${_kwh!.toStringAsFixed(1)} kWh/100km',
                  basis: _kwh == null ? EnergyBasis.none : EnergyBasis.userSetting,
                  onEdit: _editKwh,
                ),
                const SizedBox(height: 6),
                Text(
                  s.t(
                    '油耗优先用 OBD 燃油率实测，其次车辆档案，最后用户设定；电耗按用户设定。行程详情会按实际里程折算并标注依据。',
                    'Fuel prefers OBD fuel-rate, then vehicle profile, then user setting. EV consumption uses your setting. The trip detail labels the basis.',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _maintenanceRow(
    S s,
    MaintenanceStatus st, {
    required VoidCallback onUseCurrent,
  }) {
    final color = st.due
        ? Colors.redAccent
        : st.warn
        ? Colors.orangeAccent
        : Colors.green;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                switch (st.item) {
                  MaintenanceItem.inspection => Icons.fact_check,
                  MaintenanceItem.tires => Icons.tire_repair,
                  MaintenanceItem.brakes => Icons.settings,
                  _ => Icons.build,
                },
                size: 16,
                color: color,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  st.summary,
                  style: TextStyle(color: color, fontSize: 13),
                ),
              ),
              if (st.item == MaintenanceItem.inspection)
                TextButton(
                  onPressed: _pickInspectionDate,
                  child: Text(s.t('设置日期', 'Set date')),
                )
              else
                TextButton(
                  onPressed: onUseCurrent,
                  child: Text(s.t('设为当前里程', 'Use current')),
                ),
            ],
          ),
          LinearProgressIndicator(
            value: st.progress,
            minHeight: 4,
            backgroundColor: Colors.white12,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ],
      ),
    );
  }

  Widget _energyRow(
    S s, {
    required String label,
    required String value,
    required EnergyBasis basis,
    VoidCallback? onEdit,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white60, fontSize: 13),
            ),
          ),
          Text(
            value,
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              basis.label,
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ),
          if (onEdit != null)
            IconButton(
              onPressed: onEdit,
              icon: const Icon(Icons.edit, size: 16),
              tooltip: s.t('编辑', 'Edit'),
            ),
        ],
      ),
    );
  }

  Future<void> _pickInspectionDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_inspection) ?? now,
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 2),
    );
    if (picked == null) return;
    setState(() {
      _inspection =
          '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    });
    await _save();
  }

  Future<void> _editKwh() async {
    final ctrl = TextEditingController(text: _kwh?.toString() ?? '');
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.current.t('电耗 kWh/100km', 'Consumption kWh/100km')),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(hintText: '例如 15'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, double.tryParse(ctrl.text.trim())),
            child: Text(S.current.t('保存', 'Save')),
          ),
        ],
      ),
    );
    if (value == null) return;
    setState(() => _kwh = value > 0 ? value : null);
    await _save();
  }

  Widget _card({required Widget child}) => Container(
    margin: const EdgeInsets.symmetric(vertical: 4),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: CardStyle.cardColor,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: CardStyle.borderColor),
    ),
    child: child,
  );
}
