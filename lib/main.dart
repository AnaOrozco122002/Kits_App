import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:permission_handler/permission_handler.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const RobokitApp());
}

class RobokitApp extends StatelessWidget {
  const RobokitApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Paleta gris oscuro + botones blancos
    const bg = Color(0xFF121212);
    const surface = Color(0xFF1A1A1A);
    const white = Color(0xFFFFFFFF);

    final scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: white,
      onPrimary: Colors.black,
      secondary: white,
      onSecondary: Colors.black,
      surface: surface,
      onSurface: white,
      background: bg,
      onBackground: white,
      error: Color(0xFFFF4D4D),
      onError: Colors.black,
      tertiary: Colors.white70,
      onTertiary: Colors.black,
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: scheme,
        scaffoldBackgroundColor: bg,
        appBarTheme: const AppBarTheme(
          backgroundColor: bg,
          foregroundColor: white,
          elevation: 0,
          toolbarHeight: 32,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: white,
            foregroundColor: Colors.black,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: Colors.white10,
          labelStyle: const TextStyle(color: white, fontSize: 11),
          side: const BorderSide(color: Colors.white24, width: 1),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
        ),
        listTileTheme: const ListTileThemeData(
          iconColor: white,
          textColor: white,
        ),
        dividerColor: Colors.white12,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final FlutterBluetoothSerial _bt = FlutterBluetoothSerial.instance;

  BluetoothConnection? _connection;
  bool _isConnecting = false;
  bool get _isConnected => _connection?.isConnected == true;

  BluetoothDevice? _selected; // último seleccionado
  String? _connectedName;

  StreamSubscription<BluetoothDiscoveryResult>? _scanSub;
  bool _isDiscovering = false;
  Timer? _linkWatchdog;

  @override
  void initState() {
    super.initState();
    _initBluetooth();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _linkWatchdog?.cancel();
    _connection?.dispose();
    _connection = null;
    super.dispose();
  }

  Future<void> _initBluetooth() async {
    await _ensurePermissions();
    final state = await _bt.state;
    if (state != BluetoothState.STATE_ON) {
      await _bt.requestEnable();
    }
  }

  Future<void> _ensurePermissions() async {
    final reqs = <Permission>[
      Permission.bluetooth,
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
      Permission.locationWhenInUse, // necesario para discovery en Android <= 11
    ];
    await reqs.request();
  }

  // ---------- Escaneo ----------
  Future<void> _openScanSheet() async {
    try {
      if ((await _bt.isDiscovering) == true) {
        await _bt.cancelDiscovery();
      }
    } catch (_) {}

    final discovered = <String, BluetoothDevice>{};
    setState(() => _isDiscovering = true);

    _scanSub?.cancel();
    _scanSub = _bt.startDiscovery().listen((r) {
      discovered[r.device.address] = r.device;
    });

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) {
        return _ScanSheet(
          discoveredMap: discovered,
          // tocar = seleccionar + cerrar + autoconectar
          onDeviceTap: (d) async {
            setState(() => _selected = d);
            Navigator.of(ctx).pop();
            await Future.delayed(const Duration(milliseconds: 120));
            _connectSelected();
          },
          onClose: () => Navigator.of(ctx).pop(),
          stopScan: () async {
            try { await _bt.cancelDiscovery(); } catch (_) {}
          },
        );
      },
    );

    try { await _bt.cancelDiscovery(); } catch (_) {}
    _scanSub?.cancel();
    setState(() => _isDiscovering = false);
  }

  // ---------- Conexión / Desconexión ----------
  void _handleDisconnected([String why = 'Conexión finalizada']) {
    _linkWatchdog?.cancel();
    _linkWatchdog = null;
    _connection?.dispose();
    _connection = null;
    _connectedName = null;
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
    }
  }

  Future<void> _connectSelected() async {
    if (_selected == null || _isConnecting) return;
    setState(() => _isConnecting = true);

    try {
      try {
        if ((await _bt.isDiscovering) == true) await _bt.cancelDiscovery();
      } catch (_) {}

      final conn = await BluetoothConnection.toAddress(_selected!.address);
      setState(() {
        _connection = conn;
        _isConnecting = false;
        _connectedName = (_selected!.name ?? '').trim().isEmpty
            ? _selected!.address
            : _selected!.name;
      });

      _connection!.input?.listen((data) {
        final _ = utf8.decode(data);
      }).onDone(() {
        _handleDisconnected('El dispositivo se desconectó');
      });

      _linkWatchdog?.cancel();
      _linkWatchdog = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!mounted) return;
        if (_connection == null || _connection?.isConnected != true) {
          _handleDisconnected('Conexión no disponible');
        }
      });
    } catch (e) {
      setState(() => _isConnecting = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error de conexión: $e')),
        );
      }
    }
  }

  Future<void> _disconnect() async {
    await _connection?.close();
    _handleDisconnected('Desconectado');
  }

  // ---------- Envío ----------
  void _send(String cmd) {
    if (!_isConnected) return;
    try {
      _connection!.output.add(utf8.encode(cmd));
      _connection!.output.allSent;
    } catch (_) {
      _handleDisconnected('Se perdió la conexión al enviar');
    }
  }

  // Mantener pulsado: down = cmd, up/cancel = STOP ('5')
  void _pressDown(String cmd) { if (_isConnected) _send(cmd); }
  void _pressUpStop() { if (_isConnected) _send('5'); }

  @override
  Widget build(BuildContext context) {
    final statusColor = _isConnected
        ? Colors.greenAccent
        : (_isConnecting ? Colors.amberAccent : Colors.redAccent);
    final statusText = _isConnected
        ? 'Conectado'
        : _isConnecting
        ? 'Conectando...'
        : 'Desconectado';

    return Scaffold(
      appBar: AppBar(title: const Text('')),
      body: SafeArea(
        child: Stack(
          children: [
            // ===== Marca de agua del logo (coloca assets/semillero_logo.png) =====
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Opacity(
                    opacity: 0.06, // difuminado suave
                    child: Image.asset(
                      'assets/semillero_logo.jpg',
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ),

            // ===== Contenido principal =====
            Positioned.fill(
              child: Padding(
                // sube todo (casi sin margen arriba)
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  children: [
                    const SizedBox(height: 6),

                    // BLOQUE SUPERIOR (centrado): [Chip estado] [Escanear] [Conectar último] [Desconectar]
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // Chip a la izquierda de Escanear
                        Chip(
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(statusText, style: const TextStyle(fontSize: 11)),
                              if (_isConnected && _connectedName != null)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Text(
                                    '→ ${_connectedName!}',
                                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500),
                                  ),
                                ),
                            ],
                          ),
                          backgroundColor: statusColor.withOpacity(0.15),
                          side: BorderSide(color: statusColor, width: 1),
                          avatar: Icon(
                            _isConnected
                                ? Icons.check_circle
                                : (_isConnecting ? Icons.sync : Icons.cancel),
                            size: 14,
                            color: statusColor,
                          ),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),

                        ElevatedButton.icon(
                          onPressed: _openScanSheet,
                          icon: const Icon(Icons.search, size: 18),
                          label: const Text('Escanear'),
                        ),
                        ElevatedButton.icon(
                          onPressed: (!_isConnected && !_isConnecting && _selected != null)
                              ? _connectSelected
                              : null,
                          icon: const Icon(Icons.link, size: 18),
                          label: const Text('Conectar último'),
                        ),
                        ElevatedButton.icon(
                          onPressed: _isConnected ? _disconnect : null,
                          icon: const Icon(Icons.link_off, size: 18),
                          label: const Text('Desconectar'),
                        ),
                      ],
                    ),

                    const SizedBox(height: 6),

                    // CONTROLES
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, c) {
                          final w = c.maxWidth;
                          final h = c.maxHeight;
                          final base = (w < h ? w : h);

                          // Adelante/Atrás más grandes (ligeramente corridos a la izquierda)
                          final bigBtnW = (base * 0.32).clamp(150.0, 300.0);
                          final bigBtnH = (base * 0.34).clamp(120.0, 220.0);

                          // Izquierda/Derecha
                          final smallBtnW = (base * 0.23).clamp(120.0, 230.0);
                          final smallBtnH = (base * 0.25).clamp(100.0, 190.0);

                          return Row(
                            children: [
                              // IZQUIERDA: Adelante/Atrás (alineado levemente a la izquierda)
                              Expanded(
                                flex: 11,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(8, 6, 28, 6),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: FittedBox(
                                      fit: BoxFit.contain,
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.center,
                                        children: [
                                          ControlButtonHold(
                                            icon: Icons.keyboard_arrow_up,
                                            label: 'Adelante',
                                            enabled: _isConnected,
                                            width: bigBtnW,
                                            height: bigBtnH,
                                            onDown: () => _pressDown('1'),
                                            onUpOrCancel: _pressUpStop,
                                          ),
                                          const SizedBox(height: 16),
                                          ControlButtonHold(
                                            icon: Icons.keyboard_arrow_down,
                                            label: 'Atrás',
                                            enabled: _isConnected,
                                            width: bigBtnW,
                                            height: bigBtnH,
                                            onDown: () => _pressDown('2'),
                                            onUpOrCancel: _pressUpStop,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              const SizedBox(width: 10),

                              // DERECHA: Izquierda y Derecha a los extremos
                              Expanded(
                                flex: 9,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                                  child: FittedBox(
                                    fit: BoxFit.contain,
                                    child: SizedBox(
                                      width: smallBtnW * 2 + 100,
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        crossAxisAlignment: CrossAxisAlignment.center,
                                        children: [
                                          ControlButtonHold(
                                            icon: Icons.keyboard_arrow_left,
                                            label: 'Izquierda',
                                            enabled: _isConnected,
                                            width: smallBtnW,
                                            height: smallBtnH,
                                            onDown: () => _pressDown('4'),
                                            onUpOrCancel: _pressUpStop,
                                          ),
                                          ControlButtonHold(
                                            icon: Icons.keyboard_arrow_right,
                                            label: 'Derecha',
                                            enabled: _isConnected,
                                            width: smallBtnW,
                                            height: smallBtnH,
                                            onDown: () => _pressDown('3'),
                                            onUpOrCancel: _pressUpStop,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Botón blanco con mantener pulsado
class ControlButtonHold extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool enabled;
  final double width;
  final double height;
  final VoidCallback onDown;
  final VoidCallback onUpOrCancel;

  const ControlButtonHold({
    super.key,
    required this.icon,
    required this.label,
    required this.enabled,
    required this.width,
    required this.height,
    required this.onDown,
    required this.onUpOrCancel,
  });

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(14);
    return Material(
      color: Colors.white,
      borderRadius: border,
      child: InkWell(
        borderRadius: border,
        onTapDown: enabled ? (_) => onDown() : null,
        onTap: enabled ? onUpOrCancel : null,
        onTapCancel: enabled ? onUpOrCancel : null,
        child: SizedBox(
          width: width,
          height: height,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 34, color: Colors.black),
              const SizedBox(height: 6),
              Text(label, style: const TextStyle(color: Colors.black)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Hoja modal de escaneo: SOLO dispositivos con NOMBRE (autoconecta al tocar)
class _ScanSheet extends StatefulWidget {
  final Map<String, BluetoothDevice> discoveredMap;
  final Future<void> Function(BluetoothDevice device) onDeviceTap;
  final Future<void> Function() stopScan;
  final VoidCallback onClose;

  const _ScanSheet({
    required this.discoveredMap,
    required this.onDeviceTap,
    required this.stopScan,
    required this.onClose,
  });

  @override
  State<_ScanSheet> createState() => _ScanSheetState();
}

class _ScanSheetState extends State<_ScanSheet> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final devices = widget.discoveredMap.values
        .where((d) => (d.name ?? '').trim().isNotEmpty)
        .toList()
      ..sort((a, b) => (a.name ?? '').compareTo(b.name ?? ''));

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Dispositivos con nombre',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await widget.stopScan();
                    widget.onClose();
                  },
                  icon: const Icon(Icons.close),
                  label: const Text('Cerrar'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: MediaQuery.of(context).size.height * 0.6,
              child: devices.isEmpty
                  ? const Center(
                child: Text(
                  '— Sin resultados con nombre —\nActiva Bluetooth y (en Android <=11) la Ubicación/GPS.',
                  textAlign: TextAlign.center,
                ),
              )
                  : ListView.separated(
                itemCount: devices.length,
                separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white12),
                itemBuilder: (_, i) {
                  final d = devices[i];
                  return ListTile(
                    leading: const Icon(Icons.bluetooth, color: Colors.white),
                    title: Text(d.name!, style: const TextStyle(color: Colors.white)),
                    subtitle: Text(d.address, style: const TextStyle(color: Colors.white70)),
                    onTap: () async {
                      await widget.onDeviceTap(d); // autoconecta
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
