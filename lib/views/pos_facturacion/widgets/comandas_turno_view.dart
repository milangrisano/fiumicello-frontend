import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' show HTMLAnchorElement, document;
import '../../../core/data/api_client.dart';
import '../../../core/services/realtime_service.dart';
import '../../../core/utils/formatters.dart';

/// Lista las comandas (ventas cobradas) de un turno de caja, con selector
/// interno de turno (flchas ‹ ›) para navegar entre turnos.
///
/// Diseño: TABLA con columnas (Factura, Fecha, Hora, Mesa, Pago, Ítems, Total,
/// Acciones) + fila de total acumulado. La última comanda queda ABAJO.
class ComandasTurnoView extends StatefulWidget {
  final List<Map<String, dynamic>> turnos;
  final int indiceInicial;
  /// Modo embebido: omite el AppBar/flecha (para renderizarse dentro de un
  /// layout que ya aporta la barra de navegación por pestañas).
  final bool embebido;
  const ComandasTurnoView({super.key, required this.turnos, this.indiceInicial = 0, this.embebido = false});

  @override
  State<ComandasTurnoView> createState() => _ComandasTurnoViewState();
}

class _ComandasTurnoViewState extends State<ComandasTurnoView> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _ventas = [];
  double _totalMonto = 0.0;
  // Compras del día (arqueo del turno): facturas de compra + egresos. Se
  // muestran en la pestaña Por Comanda entre las ventas y el resumen de medios.
  List<Map<String, dynamic>> _compras = [];
  double _totalCompras = 0.0;
  // Egresos del turno (para el arqueo Ventas − Egresos = Ganancia).
  double _egresos = 0.0;
  late int _idx;
  // Selector de periodo: 'turno' (como antes), 'semana', 'mes' o 'rango' (calendario).
  String _modo = 'turno';
  DateTimeRange? _rango;

  @override
  void initState() {
    super.initState();
    _idx = widget.indiceInicial.clamp(0, widget.turnos.length - 1);
    _cargar();
    // Tiempo real: una venta/comanda nueva refresca las comandas del turno.
    final rt = RealtimeService.instance;
    rt.conectar();
    rt.on('comanda:nueva', (_) => _cargar());
  }

  Map<String, dynamic> get _turnoAct => widget.turnos[_idx];

  static String _fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Rango (desde, hasta) según el modo seleccionado.
  (String, String)? _rangoActual() {
    if (_modo == 'rango' && _rango != null) {
      return (_fmt(_rango!.start), _fmt(_rango!.end));
    }
    final hoy = DateTime.now();
    if (_modo == 'semana') {
      final lunes = hoy.subtract(Duration(days: hoy.weekday - 1));
      final domingo = lunes.add(const Duration(days: 6));
      return (_fmt(lunes), _fmt(domingo));
    }
    if (_modo == 'mes') {
      final primero = DateTime(hoy.year, hoy.month, 1);
      final ultimo = DateTime(hoy.year, hoy.month + 1, 0);
      return (_fmt(primero), _fmt(ultimo));
    }
    return null;
  }

  Future<void> _cargar() async {
    setState(() => _loading = true);
    if (_modo == 'turno') {
      final idTurno = _turnoAct['id'] as int;
      final r = await ApiClient.obtenerVentasTurno(idTurno);
      // Compras del día: las trae el arqueo del turno (facturas del día
      // calendario + egresos de caja). Regla: las 24h del día son hábiles.
      var compras = <Map<String, dynamic>>[];
      var totalCompras = 0.0;
      var egresos = 0.0;
      final arq = await ApiClient.cajaArqueo(idTurno);
      if (arq.ok) {
        compras = (arq.data?['comprasDelDia'] as List? ?? [])
            .cast<Map<String, dynamic>>();
        totalCompras = _num(arq.data?['totalCompras']);
        egresos = _num(arq.data?['egresos']);
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (r.ok) {
          final lista = r.list.cast<Map<String, dynamic>>().reversed.toList();
          _ventas = lista;
          _totalMonto = lista
              .where((v) => v['anulada'] != true)
              .fold(0.0, (s, v) => s + _num(v['total']));
          _compras = compras;
          _totalCompras = totalCompras;
          _egresos = egresos;
          _error = null;
        } else {
          _error = r.message;
        }
      });
      return;
    }
    final rango = _rangoActual();
    if (rango == null) {
      setState(() => _loading = false);
      return;
    }
    final r = await ApiClient.obtenerVentasPeriodo(rango.$1, rango.$2);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r.ok) {
        final lista = r.list.cast<Map<String, dynamic>>().reversed.toList();
        _ventas = lista;
        _totalMonto = lista
            .where((v) => v['anulada'] != true)
            .fold(0.0, (s, v) => s + _num(v['total']));
        _error = null;
      } else {
        _error = r.message;
      }
    });
  }

  Future<void> _elegirRango() async {
    final hoy = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024, 1, 1),
      lastDate: hoy,
      initialDateRange: _rango,
      helpText: 'Elegir período',
      cancelText: 'Cancelar',
      confirmText: 'Aplicar',
      saveText: 'Aplicar',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _rango = picked;
      _modo = 'rango';
    });
    await _cargar();
  }

  void _cambiarModo(String m) {
    setState(() => _modo = m);
    if (m == 'rango') {
      _elegirRango();
    } else {
      _cargar();
    }
  }

  void _cambiarTurno(int delta) {
    final nuevo = _idx + delta;
    if (nuevo < 0 || nuevo >= widget.turnos.length) return;
    setState(() => _idx = nuevo);
    _cargar();
  }

  /// Etiqueta del período actual (para el nombre del archivo a exportar).
  String _etiquetaPeriodo() {
    if (_modo == 'turno') return 'turno-${_turnoAct['id']}';
    if (_modo == 'rango' && _rango != null) {
      return '${_fmt(_rango!.start)}_${_fmt(_rango!.end)}';
    }
    if (_modo == 'semana') {
      final hoy = DateTime.now();
      final lunes = hoy.subtract(Duration(days: hoy.weekday - 1));
      return 'semana-${_fmt(lunes)}';
    }
    final hoy = DateTime.now();
    return 'mes-${hoy.year}-${hoy.month.toString().padLeft(2, '0')}';
  }

  /// CSV de las comandas mostradas (Excel-friendly: BOM UTF-8, ';' como separador).
  String _csv() {
    final b = StringBuffer();
    b.write('\uFEFF'); // BOM para que Excel lea bien las tildes.
    b.write('Factura;Fecha;Hora;Mesa;Pago;Items;Total;Estado\n');
    for (final v in _ventas) {
      final mesa = [
        if (v['numero_mesa'] != null) 'Mesa ${v['numero_mesa']}',
        if (v['escenario'] != null && v['escenario'] != 'mesa') '${v['escenario']}',
      ].where((e) => e.isNotEmpty).join(' ');
      final items = _resumenItems((v['items'] as List? ?? []).cast<Map<String, dynamic>>());
      final estado = v['anulada'] == true ? 'ANULADA' : '';
      final celda = (String s) => '${s.replaceAll(';', ' - ')}';
      b.write(
          '${celda('${v['numero_factura'] ?? v['id']}')};'
          '${celda(_fecha(v['fecha']))};'
          '${celda(_hora(v['fecha']))};'
          '${celda(mesa)};'
          '${celda(_medioPago(v))};'
          '${celda(items)};'
          '${_num(v['total']).toStringAsFixed(2).replaceAll('.', ',')};'
          '${celda(estado)}\n');
    }
    b.write(
        ';${_ventas.length} comandas;Total;;;;;'
        '${_totalMonto.toStringAsFixed(2).replaceAll('.', ',')}\n');
    return b.toString();
  }

  /// Descarga un archivo (CSV/Excel) vía un data-URI + anchor del navegador.
  void _descargar(String contenido, String nombre) {
    final dataUri = 'data:text/csv;charset=utf-8,${Uri.encodeComponent(contenido)}';
    final a = document.createElement('a') as HTMLAnchorElement;
    a.href = dataUri;
    a.download = nombre;
    document.body!.appendChild(a);
    a.click();
    a.remove();
  }

  /// Exporta las comandas visibles a un archivo CSV (abre en Excel).
  void _exportarCsv() {
    if (_ventas.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('No hay comandas para exportar.')));
      return;
    }
    _descargar(_csv(), 'comandas_${_etiquetaPeriodo()}.csv');
  }

  String _fecha(dynamic fecha) => fechaCortaBogota(fecha);
  String _hora(dynamic fecha) => horaBogota(fecha);
  String _fechaTurno(dynamic fecha) => fechaCompletaBogota(fecha);

  String _resumenItems(List<dynamic> items) {
    return items.map((it) {
      final cant = _num(it['cantidad']).toInt();
      final nombre = it['nombre'] ?? '';
      final tam = it['tamanio'] != null ? ' (${it['tamanio']})' : '';
      return '$cant×$nombre$tam';
    }).join(', ');
  }

  /// Medio(s) de pago de una venta: prioriza pagos_detalle (medios REALES,
  /// incluida división de cuenta con varios medios) y cae al snapshot
  /// forma_pago_nombre de la venta. Devuelve '' si no hay ninguno.
  String _medioPago(Map<String, dynamic> v) {
    final detalle = v['pagos_detalle'];
    if (detalle is List && detalle.isNotEmpty) {
      final medios = detalle.map((p) {
        final m = p is Map ? p : const <String, dynamic>{};
        final nombre = m['medio']?.toString() ?? '';
        return nombre;
      }).where((n) => n.isNotEmpty).toSet().toList();
      if (medios.isNotEmpty) return medios.join(' + ');
    }
    return v['forma_pago_nombre']?.toString().trim() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final turnoFecha = _fechaTurno(_turnoAct['fecha']);
    final tieneAcciones =
        ApiClient.hasPermiso('ventas:eliminar') || ApiClient.isSuperadmin;
    return Scaffold(
      appBar: widget.embebido
          ? null
          : AppBar(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(context).pop(),
              ),
              title: const Text('Por Comandas'),
              actions: [
                IconButton(icon: const Icon(Icons.refresh), tooltip: 'Actualizar', onPressed: _cargar),
              ],
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text('Error: $_error', style: TextStyle(color: cs.error)))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Selector de periodo: chips Turno/Semana/Mes + calendario y, a la
                    // derecha, el botón de exportar a Excel. El contador de
                    // comandas vive junto al cajón de periodo (abajo), y el
                    // total queda fijo bajo esa línea.
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final m in ['turno', 'semana', 'mes'])
                            ChoiceChip(
                              label: Text(m == 'turno'
                                  ? 'Turno'
                                  : (m == 'semana' ? 'Semana' : 'Mes')),
                              selected: _modo == m,
                              shape: const StadiumBorder(),
                              onSelected: (_) => _cambiarModo(m),
                            ),
                          if (_modo == 'rango')
                            ChoiceChip(
                              label: Text(_rango == null
                                  ? 'Rango'
                                  : '${_fmt(_rango!.start)} → ${_fmt(_rango!.end)}'),
                              // Texto oscuro para que no se pierda sobre el
                              // turquesa de seleccionado.
                              labelStyle:
                                  const TextStyle(color: Colors.black, fontSize: 13),
                              selected: true,
                              shape: const StadiumBorder(),
                            ),
                          IconButton(
                            icon: const Icon(Icons.calendar_month),
                            tooltip: 'Elegir período (rango)',
                            onPressed: _elegirRango,
                          ),
                          // Exportar a Excel (CSV) al lado derecho de los chips.
                          IconButton(
                            icon: const Icon(Icons.download),
                            tooltip: 'Exportar a Excel',
                            onPressed: _exportarCsv,
                          ),
                        ],
                      ),
                    ),
                    // Selector de turno interno (solo en modo Turno).
                    if (_modo == 'turno')
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.chevron_left),
                                      tooltip: 'Turno anterior',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: _idx < widget.turnos.length - 1
                                          ? () => _cambiarTurno(1)
                                          : null,
                                    ),
                                    Chip(
                                      avatar: Icon(
                                        _turnoAct['estado'] == 'abierto' ? Icons.lock_open : Icons.history,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Turno #${_turnoAct['id']} · $turnoFecha'
                                        '${_turnoAct['estado'] == 'abierto' ? ' (abierto)' : ''}',
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.chevron_right),
                                      tooltip: 'Turno más reciente',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: _idx > 0 ? () => _cambiarTurno(-1) : null,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Text('${_ventas.length} comandas',
                      style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                  ],
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text('${_ventas.length} comandas',
                        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                  ),
                ),
              // Total fijo bajo la línea del cuadro de periodo (idéntico al
              // de la lista, pero anclado aquí para que siempre se vea).
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: Container(
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('TOTAL', style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text(money(_totalMonto),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
              ),
              Expanded(
                      child: _ventas.isEmpty
                          ? const Center(child: Text('No hay comandas en el período seleccionado.', style: TextStyle(color: Colors.grey)))
                          : LayoutBuilder(
                              builder: (context, c) {
                                // Móvil / tablet angosta: tarjetas apiladas (legible).
                                // PC: tabla.
                                if (c.maxWidth < 640) {
                                  final hayCompras = _compras.isNotEmpty;
                                  // Items post-ventas: compras, resumen y (en modo
                                  // turno) ganancia.
                                  final postVentas =
                                      (hayCompras ? 1 : 0) + 1 + (_modo == 'turno' ? 1 : 0);
                                  return ListView.separated(
                                    padding: const EdgeInsets.all(12),
                                    itemCount: _ventas.length + postVentas,
                                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                                    itemBuilder: (context, i) {
                                      if (i < _ventas.length) {
                                        return _cardComanda(cs, _ventas[i], tieneAcciones);
                                      }
                                      final j = i - _ventas.length;
                                      var k = 0;
                                      if (hayCompras) {
                                        if (j == k) return _bloqueCompras(cs);
                                        k++;
                                      }
                                      if (j == k) return _bloqueResumen(cs);
                                      k++;
                                      return _bloqueGanancia(cs);
                                    },
                                  );
                                }
                                // PC: tabla original + resumen por medio de pago
                                // DEBAJO de todas las comandas.
                                return SingleChildScrollView(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                  Table(
                                  border: TableBorder.all(color: cs.outlineVariant, width: 1),
                                  columnWidths: {
                                    0: const FlexColumnWidth(2.0),
                                    1: const FlexColumnWidth(1.2),
                                    2: const FlexColumnWidth(1.0),
                                    3: const FlexColumnWidth(1.4),
                                    4: const FlexColumnWidth(1.3),
                                    5: const FlexColumnWidth(3.8),
                                    6: const FlexColumnWidth(1.2),
                                    if (tieneAcciones) 7: const FlexColumnWidth(1.6),
                                  },
                                  defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                                  children: [
                                    TableRow(
                                      decoration: BoxDecoration(color: cs.surfaceContainerHighest),
                                      children: [
                                        _th(cs, 'Factura'),
                                        _th(cs, 'Fecha'),
                                        _th(cs, 'Hora'),
                                        _th(cs, 'Mesa'),
                                        _th(cs, 'Pago'),
                                        _th(cs, 'Ítems'),
                                        _th(cs, 'Total'),
                                        if (tieneAcciones) _th(cs, 'Acciones'),
                                      ],
                                    ),
                                    for (final v in _ventas)
                                      TableRow(
                                        decoration: v['anulada'] == true
                                            ? BoxDecoration(color: cs.errorContainer.withValues(alpha: 0.35))
                                            : null,
                                        children: [
                                          _celda(cs, '${v['numero_factura'] ?? v['id']}',
                                              negrita: true,
                                              tachado: v['anulada'] == true,
                                              extra: v['anulada'] == true ? ' (ANULADA)' : ''),
                                          _celda(cs, _fecha(v['fecha'])),
                                          _celda(cs, _hora(v['fecha'])),
                                          _celda(
                                            cs,
                                            [
                                              if (v['numero_mesa'] != null) 'Mesa ${v['numero_mesa']}',
                                              if (v['escenario'] != null && v['escenario'] != 'mesa') '${v['escenario']}',
                                            ].where((e) => e.isNotEmpty).join('\n'),
                                          ),
                                          _celda(cs, _medioPago(v).isEmpty ? '—' : _medioPago(v)),
                                          _celda(cs, _resumenItems((v['items'] as List? ?? []).cast<Map<String, dynamic>>())),
                                          _celda(cs, money(_num(v['total'])), alinear: true, negrita: true),
                                          if (tieneAcciones) _celdaAcciones(cs, v),
                                        ],
                                      ),
                                    // El total va FIJO bajo el selector de periodo.
                                  ],
                                  ),
                                  _bloqueCompras(cs),
                                  _bloqueResumen(cs),
                                  if (_modo == 'turno') _bloqueGanancia(cs),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
    );
  }

  /// Card de comanda para pantallas angostas (móvil). Campos apilados y
  /// legibles en lugar de la tabla de 8 columnas.
  Widget _cardComanda(ColorScheme cs, Map<String, dynamic> v, bool tieneAcciones) {
    final anulada = v['anulada'] == true;
    final mesa = [
      if (v['numero_mesa'] != null) 'Mesa ${v['numero_mesa']}',
      if (v['escenario'] != null && v['escenario'] != 'mesa') '${v['escenario']}',
    ].where((e) => e.isNotEmpty).join(' · ');
    return Container(
      decoration: BoxDecoration(
        color: anulada ? cs.errorContainer.withValues(alpha: 0.3) : cs.surfaceContainerHighest,
        border: Border.all(color: cs.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${v['numero_factura'] ?? v['id']}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    decoration: anulada ? TextDecoration.lineThrough : null,
                    decorationColor: cs.error,
                  ),
                ),
              ),
              Text(_fecha(v['fecha']),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
              const SizedBox(width: 8),
              Text(_hora(v['fecha']),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text('Mesa: ${mesa.isEmpty ? '—' : mesa}', style: const TextStyle(fontSize: 13)),
              Text('Pago: ${_medioPago(v).isEmpty ? '—' : _medioPago(v)}', style: const TextStyle(fontSize: 13)),
              Text('Total: ${money(_num(v['total']))}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 6),
          Text(_resumenItems((v['items'] as List? ?? []).cast<Map<String, dynamic>>()),
              style: const TextStyle(fontSize: 13)),
          if (anulada)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('ANULADA', style: TextStyle(color: Colors.red, fontWeight: FontWeight.w700)),
            ),
          if (tieneAcciones) ...[
            const Divider(height: 12),
            _celdaAcciones(cs, v),
          ],
        ],
      ),
    );
  }

  Widget _th(ColorScheme cs, String t) => Padding(
        padding: const EdgeInsets.all(8),
        child: Text(t, style: TextStyle(fontWeight: FontWeight.w700, color: cs.onSurface, fontSize: 13)),
      );

  Widget _celda(ColorScheme cs, String t, {bool negrita = false, bool alinear = false, bool tachado = false, String extra = ''}) => Padding(
        padding: const EdgeInsets.all(8),
        child: Text(
          '$t$extra',
          textAlign: alinear ? TextAlign.right : TextAlign.left,
          style: TextStyle(
            fontSize: 13,
            color: cs.onSurface,
            fontWeight: negrita ? FontWeight.w600 : FontWeight.normal,
            decoration: tachado ? TextDecoration.lineThrough : null,
            decorationColor: cs.error,
          ),
        ),
      );

  Widget _celdaAcciones(ColorScheme cs, Map<String, dynamic> v) {
    final anulada = v['anulada'] == true;
    // Alinear con hasPermiso (incluye superadmin): quien puede anular (tiene
    // ventas:eliminar) también ve el borrado definitivo. Antes dependía solo
    // del rol literal 'superadmin' y con roles dinámicos el dueño (admin todos)
    // no lo veía aunque tuviera el permiso.
    final puedeAnular = ApiClient.hasPermiso('ventas:eliminar');
    final puedeBorrar = ApiClient.hasPermiso('ventas:eliminar');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (puedeAnular && !anulada)
            IconButton(
              icon: const Icon(Icons.cancel_outlined, size: 18),
              tooltip: 'Anular (excluir de totales)',
              visualDensity: VisualDensity.compact,
              onPressed: () => _anular(v),
            ),
          if (puedeBorrar)
            IconButton(
              icon: Icon(Icons.delete_outline, size: 18, color: cs.error),
              tooltip: 'Borrar definitivamente (solo superadmin)',
              visualDensity: VisualDensity.compact,
              onPressed: () => _borrar(v),
            ),
          if (!puedeAnular && !puedeBorrar) const Text('—'),
        ],
      ),
    );
  }

  Future<void> _anular(Map<String, dynamic> v) async {
    final id = v['id'];
    final motivoCtrl = TextEditingController();
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Anular factura'),
        content: StatefulBuilder(builder: (_ctx, setStateDlg) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('¿Anular ${v['numero_factura']} por ${money(_num(v['total']))}?',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('El registro se conserva con el motivo, pero se excluye de totales, caja y resúmenes.',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 10),
              // Caja de motivo: obliga a describir el porqué (trazabilidad).
              TextField(
                controller: motivoCtrl,
                autofocus: true,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Motivo de la anulación (obligatorio)',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          );
        }),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, null), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () {
              // Requiere motivo: si está vacío, no cierra el diálogo.
              if (motivoCtrl.text.trim().isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Indica el motivo de la anulación.')));
                return;
              }
              Navigator.pop(context, {'motivo': motivoCtrl.text.trim()});
            },
            child: const Text('Anular'),
          ),
        ],
      ),
    );
    if (result == null) return;
    final r = await ApiClient.anularVenta(id, motivo: result['motivo']?.toString());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(r.ok ? 'Venta anulada.' : r.message)));
    if (r.ok) _cargar();
  }

  Future<void> _borrar(Map<String, dynamic> v) async {
    final id = v['id'];
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Borrar factura — SUPERADMIN'),
        content: Text('¿BORRAR DEFINITIVAMENTE ${v['numero_factura']} por ${money(_num(v['total']))}? '
            'Se elimina el registro por completo y de los totales. Esta acción no se puede deshacer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Borrar definitivamente'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final r = await ApiClient.eliminarVenta(id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(r.ok ? 'Venta eliminada.' : r.message)));
    if (r.ok) _cargar();
  }

  double _num(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim()) ?? 0.0;
    return 0.0;
  }

  /// Bloque "Compras del día": facturas de compra (proveedor) del día
  /// calendario del turno + egresos de caja. Va entre las ventas y el resumen
  /// de medios de pago en la pestaña Por Comanda (decisión Enrique 2026-12-16).
  Widget _bloqueCompras(ColorScheme cs) {
    if (_compras.isEmpty) return const SizedBox.shrink();
    Widget fila(Map c) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '${c['fuente'] == 'egreso' ? '🔻' : '🧾'} ${c['nombre']}'
                  '${(c['detalle'] != null && (c['detalle'] as String).isNotEmpty) ? ' · ${c['detalle']}' : ''}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              Text(money(_num(c['monto'])),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border.all(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Compras del día',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  Text('${_compras.length} registros',
                      style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            const Divider(height: 1),
            ..._compras.map(fila),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total compras del día',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  Text(money(_totalCompras),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Arqueo del turno: Ventas − Egresos = Ganancias (decisión Enrique 2026-12-16).
  /// Se muestra en la pestaña Por Comanda, debajo del resumen de medios, de modo
  /// que sea consultable en cualquier turno (cerrado o no). Solo en modo turno.
  Widget _bloqueGanancia(ColorScheme cs) {
    final ventas = _totalMonto;
    final ganancia = ventas - _egresos;
    final hayVentas = _ventas.where((v) => v['anulada'] != true).isNotEmpty;
    if (!hayVentas) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xFFC65D3B), Color(0xFFB3502F), Color(0xFFC9A227)],
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _filaGan('Ventas del turno', money(ventas), color: const Color(0xFFF0D9A6)),
            _filaGan('Egresos', '- ${money(_egresos)}', color: const Color(0xFFF0C2A8)),
            const Divider(height: 14, color: Color(0x66FFFFFF)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('GANANCIA DEL TURNO', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                Text(money(ganancia), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 20)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _filaGan(String label, String valor, {required Color color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 14)),
            Text(valor, style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w700)),
          ],
        ),
      );

  /// Bloque "Resumen por medio de pago" (diseño Ledger aprobado por Enrique,
  /// paleta Maratea): recuadro ancho completo con margen, filas Medio/Total/%,
  /// TOTAL con líneas terracota sólidas arriba y abajo. DEBAJO de las comandas.
  Widget _bloqueResumen(ColorScheme cs) {
    final terracota = cs.primary; // #C65D3B en tema light
    final medios = _totalesPorMedio();
    final nComandas = _ventas.where((v) => v['anulada'] != true).length;
    final totalMedios = medios.values.fold(0.0, (s, x) => s + x);
    final pct = (double m) =>
        totalMedios > 0 ? '${(m / totalMedios * 100).round()}%' : '0%';
    Widget fila(String medio, double monto, String pct) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(medio, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              Text(pct, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              Text(money(monto),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ),
        );
    return Padding(
      // El margen HORIZONTAL lo aporta el ListView/scroll (12px) como al resto
      // de las comandas; aquí solo separación vertical -> ancho uniforme.
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      child: Container(
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border.all(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Resumen por medio de pago',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  Text('$nComandas comandas',
                      style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            const Divider(height: 1),
            ...medios.entries.map((e) => fila(e.key, e.value, pct(e.value))),
            // TOTAL: líneas terracota sólidas arriba y abajo (requisito Enrique).
            Container(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: terracota, width: 2),
                  bottom: BorderSide(color: terracota, width: 2),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('TOTAL', style: TextStyle(fontWeight: FontWeight.w700)),
                  Text(money(totalMedios),
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: terracota, fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Totales por medio de pago de las ventas visibles (excluye anuladas),
  /// sumando los `pagos_detalle` reales (medio + monto). Devuelve un Map
  /// mantenido por orden de aparición.
  Map<String, double> _totalesPorMedio() {
    final orden = <String>[];
    final suma = <String, double>{};
    for (final v in _ventas) {
      if (v['anulada'] == true) continue;
      final detalle = v['pagos_detalle'];
      if (detalle is List && detalle.isNotEmpty) {
        for (final p in detalle) {
          if (p is! Map) continue;
          final m = p['medio']?.toString().trim() ?? '';
          final key = m.isEmpty ? 'Sin especificar' : m;
          if (!suma.containsKey(key)) {
            suma[key] = 0.0;
            orden.add(key);
          }
          suma[key] = suma[key]! + _num(p['monto']);
        }
      } else {
        // Sin pagos_detalle: cae al snapshot de la venta.
        final m = v['forma_pago_nombre']?.toString().trim() ?? '';
        final key = m.isEmpty ? 'Sin especificar' : m;
        if (!suma.containsKey(key)) {
          suma[key] = 0.0;
          orden.add(key);
        }
        suma[key] = suma[key]! + _num(v['total']);
      }
    }
    return {for (final k in orden) k: suma[k]!};
  }
}