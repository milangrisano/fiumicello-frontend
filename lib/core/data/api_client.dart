import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState, WidgetsBinding;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Simple result wrapper (avoids Dart 'records' — the dev SDK is older).
class PostResult {
  final bool ok;
  final String message;
  PostResult(this.ok, this.message);
}

class ListResult {
  final bool ok;
  final List<dynamic> list;
  final String message;
  ListResult(this.ok, this.list, this.message);
}

class TokenResult {
  final bool ok;
  final Map<String, dynamic>? data;
  final String message;
  TokenResult(this.ok, this.data, this.message);
}

/// Centralized HTTP client for the whole app.
class ApiClient {
  ApiClient._();

  static const String _apiBaseOverride =
      String.fromEnvironment('API_BASE', defaultValue: '');

  static const _tokenKey = 'auth_token';
  static const _userKey = 'auth_user';

  static String? _token;
  static Map<String, dynamic>? _user;
  static Set<String> _permisos = {};

  static bool get isLoggedIn => _token != null && _token!.isNotEmpty;
  static String? get currentEmail => _user?['email'] as String?;
  static String? get currentRol => _user?['rol'] as String?;
  /// ID del usuario logueado (para evitar que un admin se desactive a sí mismo).
  static int? get userId => _user?['id'] as int?;
  static bool get isSuperadmin => currentRol == 'superadmin';
  static bool get isAdmin => currentRol == 'admin';
  static Set<String> get permisos => _permisos;
  static bool hasPermiso(String p) => isSuperadmin || _permisos.contains(p);

  /// Loads the current user's permissions from the backend (if logged in).
  static Future<void> cargarPermisos() async {
    if (!isLoggedIn) return;
    final r = await misPermisos();
    if (r.ok) {
      _permisos = (r.data?['permisos'] as List? ?? <String>[]).cast<String>().toSet();
    }
  }

  // ====================== Reauth automático (cookie HttpOnly) ======================
  // El JWT de acceso es corto (p. ej. 15 min). Para que la app no muera si queda
  // abierta mucho tiempo, se refresca la sesión con la cookie HttpOnly en dos
  // vías: (1) al restaurar la sesión, y (2) con un Timer periódico (~10 min)
  // mientras hay sesión. El refresh rota el token en el servidor.
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  static Timer? _refreshTimer;
  static Timer? _inactividadTimer;
  static Duration _inactividadMax = const Duration(minutes: 30);

  /// Tiempo de inactividad en minutos antes de desloguear (desde backend).
  static int get inactividadMinutos => _inactividadMax.inMinutes;

  /// Consulta la config pública del backend (inactividad, ...) y la guarda.
  static Future<void> cargarConfig() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/config'),
        headers: {'Accept': 'application/json'},
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map?;
        final m = (d?['inactividadMin'] as num?)?.toInt();
        if (m != null && m > 0) _inactividadMax = Duration(minutes: m);
      }
    } catch (_) {}
  }
  /// Versión de deploy del backend (endpoint público /health). Sirve para
  /// verificar en runtime qué backend está sirviendo y que coincida con la del
  /// frontend. Devuelve '' si no se puede leer.
  static String backendVersion = '';
  static Future<String> leerBackendVersion() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/health'),
        headers: {'Accept': 'application/json'},
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map?;
        final v = (d?['version'] as String?) ?? '';
        if (v.isNotEmpty) backendVersion = v;
        return backendVersion;
      }
    } catch (_) {}
    return backendVersion;
  }
  static DateTime? _tokenExpira; // momento en que vence el access (si se conoce)

  /// Si el access token vence pronto (< 2 min) o ya venció, renueva la sesión.
  /// Devuelve true si el token está fresco (sin necesidad de renovar o ya ok).
  static bool _tokenNecesitaRefresh() {
    final exp = _tokenExpira;
    if (exp == null) return false;
    return exp.difference(DateTime.now()).inSeconds < 120;
  }

  /// Renueva el access token usando la cookie HttpOnly (POST /auth/refresh).
  /// Actualiza `_token`/`_user` si hay una cookie válida. Devuelve true si ok.
  static Future<bool> refreshIfNeeded() async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/refresh'),
        headers: {'Content-Type': 'application/json'},
        body: '{}',
      );
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        final t = (body is Map) ? body['access_token'] as String? : null;
        if (t != null && t.isNotEmpty) {
          _token = t;
          _tokenExpira = _decodificarExp(t);
          final u = (body is Map) ? body['user'] : null;
          if (u is Map) _user = Map<String, dynamic>.from(u);
          await _persistirUser();
          return true;
        }
      } else if (res.statusCode == 401) {
        // Cookie inválida/revocada o cadena comprometida -> cerrar sesión.
        await logout();
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static void iniciarAutoRefresh() {
    _refreshTimer?.cancel();
    // Revisa cada minuto; renueva SOLO cuando el access vence pronto (< 2 min)
    // o ya venció. Así se mantiene el token fresco antes de que caduque sin
    // sobrecargar el servidor con refrescos constantes.
    _refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_token != null && _token!.isNotEmpty && _tokenNecesitaRefresh()) {
        refreshIfNeeded();
      }
    });
  }

  static void detenerAutoRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  /// Arranca el conteo de inactividad: si pasan `inactividadMax` minutos sin que
  /// se registre actividad del usuario, hace logout automático. Se reinicia con
  /// cada [registrarActividad].
  static void iniciarTimerInactividad() {
    detenerTimerInactividad();
    _inactividadTimer = Timer(_inactividadMax, () {
      if (_token != null && _token!.isNotEmpty) {
        logout(); // cierra sesión por inactividad
        // Redirige al login (si hay Navigator montado).
        WidgetsBinding.instance.addPostFrameCallback((_) {
          navigatorKey.currentState
              ?.pushNamedAndRemoveUntil('/login', (route) => false);
        });
      }
    });
  }

  /// Reinicia el contador de inactividad (se llama desde la UI en cada
  /// interacción del usuario: pointer, teclado, scroll, etc.).
  static void registrarActividad() {
    if (_inactividadTimer == null) return;
    iniciarTimerInactividad(); // reinicia el conteo
  }

  static void detenerTimerInactividad() {
    _inactividadTimer?.cancel();
    _inactividadTimer = null;
  }

  /// Lee el `exp` (epoch) del JWT para saber cuándo vence; null si no se puede.
  static DateTime? _decodificarExp(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length < 2) return null;
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      final exp = (payload is Map) ? payload['exp'] : null;
      if (exp is int && exp > 0) return DateTime.fromMillisecondsSinceEpoch(exp * 1000);
    } catch (_) {}
    return null;
  }

  static Future<void> _persistirUser() async {
    if (_user == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userKey, jsonEncode(_user!));
  }

  static String get baseUrl {
    if (_apiBaseOverride.isNotEmpty) {
      if (_apiBaseOverride.startsWith('/')) {
        try {
          return Uri.base.resolve(_apiBaseOverride).toString().replaceAll(RegExp(r'/+$'), '');
        } catch (_) {
          return _apiBaseOverride;
        }
      }
      return _apiBaseOverride;
    }
    final host = Uri.base.host;
    if (host.isEmpty || host == 'localhost' || host == '127.0.0.1') {
      return 'http://localhost:3000/api';
    }
    return 'http://$host:3000/api';
  }

  /// Token JWT actual (para autenticar el handshake del WebSocket).
  static String? get token => _token;

  /// URL del WebSocket (Socket.IO) del backend — mismo host/puerto que baseUrl.
  static String get socketUrl {
    final base = Uri.parse(baseUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    return '$scheme://${base.host}:${base.port}';
  }

  static Future<void> restoreSession() async {
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(_tokenKey);
    _tokenExpira = _decodificarExp(_token ?? '');
    final u = prefs.getString(_userKey);
    if (u != null && u.isNotEmpty) {
      try {
        _user = Map<String, dynamic>.from(jsonDecode(u));
      } catch (_) {
        _user = null;
      }
    }
    // Solo hay algo que renovar si existe una sesión previa (un access guardado o
    // una cookie HttpOnly). En el landing público (sin token) NO se llama a
    // /auth/refresh: no hay cookie que renovar y hacerlo dispararía un 401 -> logout
    // que bloquearía la navegación a /login (bug del botón "Ingresar").
    if (_token == null || _token!.isEmpty) {
      return; // sin sesión previa: no hay cookie que renovar, no arrancar timer
    }
    // Si hay token, intenta renovar de inmediato (recarga con access vencido)
    // y arranca el refresco periódico.
    await refreshIfNeeded();
    iniciarAutoRefresh();
    await cargarPermisos();
    // Carga la config (inactividad) y arranca el conteo de inactividad.
    await cargarConfig();
    iniciarTimerInactividad();
  }

  /// Login. Devuelve PostResult con el mensaje REAL del backend (p. ej.
  /// "Tu cuenta está desactivada." / "Tu cuenta está pendiente de aprobación.")
  /// para que la UI no lo pise con un texto genérico.
  static Future<PostResult> login(String email, String password) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    );
    if (res.statusCode != 200) {
      // Extraer el mensaje real del backend si viene (message del error JSON).
      String msg = 'Email o contraseña incorrectos.';
      try {
        final err = Map<String, dynamic>.from(jsonDecode(res.body));
        if (err['message'] is String && (err['message'] as String).isNotEmpty) {
          msg = err['message'] as String;
        }
      } catch (_) {}
      return PostResult(false, msg);
    }
    final body = Map<String, dynamic>.from(jsonDecode(res.body));
    final token = body['access_token'] as String?;
    if (token == null || token.isEmpty) {
      return PostResult(false, 'No se recibió sesión.');
    }
    _token = token;
    _tokenExpira = _decodificarExp(token);
    _user = Map<String, dynamic>.from(body['user']);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_userKey, jsonEncode(_user!));
    iniciarAutoRefresh(); // refresh automático mientras haya sesión
    await cargarPermisos(); // load role permissions for the dynamic menu
    await cargarConfig(); // inactividad desde backend
    iniciarTimerInactividad();
    return PostResult(true, '');
  }

  static Future<void> logout() async {
    // Revoca la cookie HttpOnly en el backend (borra la sesión del dispositivo).
    try {
      await http.post(
        Uri.parse('$baseUrl/auth/logout'),
        headers: {'Content-Type': 'application/json'},
        body: '{}',
      );
    } catch (_) {}
    detenerAutoRefresh();
    detenerTimerInactividad();
    _token = null;
    _tokenExpira = null;
    _user = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_userKey);
  }

  static Future<PostResult> register(String email) =>
      _post('/auth/register', {'email': email});

  static Future<PostResult> verify(email, code, password) =>
      _post('/auth/verify', {'email': email, 'code': code, 'password': password});

  static Future<PostResult> verifyCode(String email, String code) =>
      _post('/auth/verify-code', {'email': email, 'code': code});

  static Future<PostResult> forgotPassword(String email) =>
      _post('/auth/forgot-password', {'email': email});

  static Future<PostResult> resetPassword(email, token, password) =>
      _post('/auth/reset-password', {'email': email, 'token': token, 'password': password});

  /// Cambia la contraseña del usuario logueado (requiere el token actual).
  static Future<PostResult> cambiarContrasena(
      String passwordActual, String passwordNueva) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/cambiar-contrasena'),
        headers: _headers(),
        body: jsonEncode({
          'passwordActual': passwordActual,
          'passwordNueva': passwordNueva,
        }),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<ListResult> listServicios() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/auth/servicios'), headers: _headers());
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  static Future<TokenResult> generarServicio(String nombre) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/servicios'),
        headers: _headers(),
        body: jsonEncode({'nombre': nombre}),
      );
      if (res.statusCode == 201) {
        return TokenResult(true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return TokenResult(false, null, _msg(res.body));
    } catch (e) {
      return TokenResult(false, null, '$e');
    }
  }

  static Future<PostResult> revocarServicio(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/auth/servicios/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Facturas (compra) ----
  static Future<PostResult> borrarFactura(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/facturas/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Comprobantes ----
  static Future<PostResult> borrarComprobante(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/comprobantes/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  /// Crea una factura de compra (POST /facturas). Puede incluir el nombre del
  /// archivo de imagen (archivo) para vincular la foto del recibo.
  static Future<PostResult> crearFactura(Map<String, dynamic> payload) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/facturas'),
        headers: _headers(),
        body: jsonEncode(payload),
      );
      return PostResult(res.statusCode == 201 || res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  /// Crea un comprobante de pago (POST /comprobantes). Puede incluir el nombre
  /// del archivo de imagen (archivo) para vincular la foto del recibo.
  static Future<PostResult> crearComprobante(Map<String, dynamic> payload) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/comprobantes'),
        headers: _headers(),
        body: jsonEncode(payload),
      );
      return PostResult(res.statusCode == 201 || res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<ListResult> listPendientes() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/usuarios/pendientes'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  static Future<PostResult> aprobar(int id) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/usuarios/$id/aprobar'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Users ----
  static Future<ListResult> listUsuarios() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/usuarios'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  /// Desactivar ('desactivado') o reactivar ('aprobado') el acceso de un usuario.
  static Future<PostResult> cambiarEstadoUsuario(int id, String estado) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/usuarios/$id/estado'),
        headers: _headers(),
        body: jsonEncode({'estado': estado}),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> asignarRolUsuario(int id, String rol) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/usuarios/$id/rol'),
        headers: _headers(),
        body: jsonEncode({'rol': rol}),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Permissions & Roles ----
  static Future<TokenResult> misPermisos() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/mis-permisos'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        return TokenResult(true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return TokenResult(false, null, _msg(res.body));
    } catch (e) {
      return TokenResult(false, null, '$e');
    }
  }

  static Future<ListResult> listRoles() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/roles'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  static Future<ListResult> catalogoPermisos() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/roles/catalogo'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  /// Catálogo jerárquico (árbol de 3 niveles: Botón → Pestaña → CRUD) que la
  /// GUI de roles renderiza como expansion tree.
  static Future<ListResult> catalogoArbol() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/auth/roles/catalogo-arbol'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  static Future<PostResult> crearRol(String nombre, String descripcion, List<String> permisos) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/roles'),
        headers: _headers(),
        body: jsonEncode({'nombre': nombre, 'descripcion': descripcion, 'permisos': permisos}),
      );
      return PostResult(res.statusCode == 200 || res.statusCode == 201, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> actualizarRol(
      String nombreOriginal, String nombreNuevo, String descripcion, List<String> permisos) async {
    try {
      final res = await http.put(
        Uri.parse('$baseUrl/auth/roles/$nombreOriginal'),
        headers: _headers(),
        body: jsonEncode({'nombre': nombreNuevo, 'descripcion': descripcion, 'permisos': permisos}),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> eliminarRol(String nombre) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/auth/roles/$nombre'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Carta (menu) ----
  /// Public menu — works without a token.
  static Future<TokenResult> obtenerCarta() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/carta'));
      if (res.statusCode == 200) {
        return TokenResult(true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return TokenResult(false, null, _msg(res.body));
    } catch (e) {
      return TokenResult(false, null, '$e');
    }
  }

  /// Admin: all products (active + disabled) for the products page.
  static Future<TokenResult> obtenerCartaAdmin() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/carta/administracion'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        return TokenResult(true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return TokenResult(false, null, _msg(res.body));
    } catch (e) {
      return TokenResult(false, null, '$e');
    }
  }

  static Future<PostResult> toggleProductoActivo(int id) async {
    return _postAuth('/carta/items/$id/toggle', const {});
  }

  static Future<PostResult> crearCategoria(String nombre, {int orden = 0}) async {
    return _postAuth('/carta/categorias', {'nombre': nombre, 'orden': orden});
  }

  static Future<PostResult> actualizarCategoria(int id, String nombre, {int? orden}) async {
    try {
      final res = await http.put(
        Uri.parse('$baseUrl/carta/categorias/$id'),
        headers: _headers(),
        body: jsonEncode({'nombre': nombre, 'orden': orden ?? 0}),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> eliminarCategoria(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/carta/categorias/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> crearItemCarta(Map<String, dynamic> item) async {
    return _postAuth('/carta/items', item);
  }

  static Future<PostResult> actualizarItemCarta(int id, Map<String, dynamic> item) async {
    try {
      final res = await http.put(
        Uri.parse('$baseUrl/carta/items/$id'),
        headers: _headers(),
        body: jsonEncode(item),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> eliminarItemCarta(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/carta/items/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Ventas (POS) ----
  static Future<PostResult> crearVenta(Map<String, dynamic> venta) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/ventas'),
        headers: _headers(),
        body: jsonEncode(venta),
      );
      return PostResult(res.statusCode == 200 || res.statusCode == 201, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<ListResult> listarVentas() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/ventas?limit=100'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  /// Resumen contable agregado (totales, ítems, KPIs) para un período.
  /// Devuelve (ok, data o null, mensaje).
  static Future<(bool, Map<String, dynamic>?, String)> obtenerResumen(
      String periodo, String? referencia, {String? desde, String? hasta}) async {
    try {
      var uri = '$baseUrl/resumenes?periodo=$periodo';
      if (referencia != null && referencia.isNotEmpty) {
        uri += '&referencia=$referencia';
      }
      if (desde != null && desde.isNotEmpty) {
        uri += '&desde=$desde';
      }
      if (hasta != null && hasta.isNotEmpty) {
        uri += '&hasta=$hasta';
      }
      final res = await http.get(Uri.parse(uri), headers: _headers());
      if (res.statusCode == 200) {
        return (true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return (false, null, _msg(res.body));
    } catch (e) {
      return (false, null, '$e');
    }
  }

  static Future<String?> ultimaFechaResumen() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/resumenes/ultima-fecha'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final body = res.body.trim();
        if (body.isEmpty || body == 'null') return null;
        final s = (body.startsWith('"') && body.endsWith('"'))
            ? body.substring(1, body.length - 1)
            : body;
        return s.isEmpty ? null : s;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Resumen contable (haber/deber): ventas vs gastos por período.
  static Future<(bool, Map<String, dynamic>?, String)> obtenerContable(
      {String? periodo,
      String? referencia,
      String? desde,
      String? hasta}) async {
    try {
      var uri = '$baseUrl/resumenes/contable?periodo=${periodo ?? 'mes'}';
      if (referencia != null && referencia.isNotEmpty) uri += '&referencia=$referencia';
      if (desde != null && desde.isNotEmpty) uri += '&desde=$desde';
      if (hasta != null && hasta.isNotEmpty) uri += '&hasta=$hasta';
      final res = await http.get(Uri.parse(uri), headers: _headers());
      if (res.statusCode == 200) {
        return (true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return (false, null, _msg(res.body));
    } catch (e) {
      return (false, null, '$e');
    }
  }

  /// Asigna manualmente un comprobante de pago a una factura (trasabilidad).
  static Future<(bool, String, Map<String, dynamic>?)> subirImagenOcr(
      List<int> bytes, String nombre,
      {String? tipo}) async {
    try {
      final uri = '$baseUrl/ocr/subir${tipo != null ? '?tipo=$tipo' : ''}';
      final req = http.MultipartRequest('POST', Uri.parse(uri))
        ..headers.addAll(_authHeaders())
        ..files.add(http.MultipartFile.fromBytes('archivo', bytes, filename: nombre));
      final streamed = await req.send().timeout(const Duration(seconds: 120));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final d = Map<String, dynamic>.from(jsonDecode(res.body));
        return (true, '', d);
      }
      return (false, _msg(res.body), null);
    } catch (e) {
      return (false, '$e', null);
    }
  }

  /// Escáner — Fase 1: sube la foto y devuelve el resultado procesado
  /// (previsualización) con su id. No guarda nada en destino.
  /// Opcional: [esquinas] = 8 números (x1,y1, x2,y2, x3,y3, x4,y4) en píxeles
  /// de la imagen original (TL,TR,BR,BL) para enderezar manualmente (Nivel 2).
  static Future<(bool, String, Map<String, dynamic>?)> escanearPrevisualizar(
      List<int> bytes, String nombre,
      {List<num>? esquinas}) async {
    try {
      final uri = '$baseUrl/escaneo/previsualizar';
      final req = http.MultipartRequest('POST', Uri.parse(uri))
        ..headers.addAll(_authHeaders())
        ..files.add(http.MultipartFile.fromBytes('archivo', bytes, filename: nombre));
      if (esquinas != null && esquinas.length == 8) {
        req.fields['esquinas'] = esquinas.join(',');
      }
      final streamed = await req.send().timeout(const Duration(seconds: 60));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final d = Map<String, dynamic>.from(jsonDecode(res.body));
        return (true, '', d);
      }
      return (false, _msg(res.body), null);
    } catch (e) {
      return (false, '$e', null);
    }
  }

  /// Escáner — Fase 2: confirma la previsualización (id) y guarda el archivo
  /// estructurado + registro en BD. Si no se pasa `tipo`, el backend lo
  /// detecta con la IA.
  static Future<(bool, String, Map<String, dynamic>?)> escanearConfirmar(
      String id,
      {String? tipo, String? fecha, String? referencia, String? proveedor, num? total}) async {
    try {
      final uri = '$baseUrl/escaneo/confirmar';
      final res = await http.post(
        Uri.parse(uri),
        headers: {..._headers(), 'Content-Type': 'application/json'},
        body: jsonEncode({
          'id': id,
          if (tipo != null) 'tipo': tipo,
          if (fecha != null) 'fecha': fecha,
          if (referencia != null) 'referencia': referencia,
          if (proveedor != null) 'proveedor': proveedor,
          if (total != null) 'total': total,
        }),
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final d = Map<String, dynamic>.from(jsonDecode(res.body));
        return (true, '', d);
      }
      return (false, _msg(res.body), null);
    } catch (e) {
      return (false, '$e', null);
    }
  }
  static Future<(bool, String)> asignarComprobante(
      int facturaId, int comprobanteId) async {
    try {
      final res = await http.patch(
        Uri.parse('$baseUrl/resumenes/asignar-comprobante'),
        headers: {..._headers(), 'Content-Type': 'application/json'},
        body: jsonEncode({'facturaId': facturaId, 'comprobanteId': comprobanteId}),
      );
      if (res.statusCode == 200) {
        final d = Map<String, dynamic>.from(jsonDecode(res.body));
        return (d['ok'] == true, (d['mensaje'] ?? '').toString());
      }
      return (false, _msg(res.body));
    } catch (e) {
      return (false, '$e');
    }
  }

  static Future<ListResult> listarFormasPago() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/ventas/formas-pago'),
        headers: _headers(),
      );
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  static Future<PostResult> crearFormaPago(String nombre) async {
    return _postAuth('/ventas/formas-pago', {'nombre': nombre});
  }

  static Future<PostResult> actualizarFormaPago(int id, String nombre, {bool? activo}) async {
    try {
      final res = await http.put(
        Uri.parse('$baseUrl/ventas/formas-pago/$id'),
        headers: _headers(),
        // No enviar 'activo' si es null (p. ej. al editar solo el nombre):
        // el backend lo interpretaría como poner activo=null (NOT NULL en BD)
        // y fallaría con 500, abortando también el guardado del nombre.
        body: jsonEncode({
          'nombre': nombre,
          if (activo != null) 'activo': activo,
        }),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> eliminarFormaPago(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/ventas/formas-pago/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  // ---- Pedidos (POS orders) ----
  static Future<PostResult> crearPedido(Map<String, dynamic> pedido) async {
    try {
      final res = await http.post(Uri.parse('$baseUrl/pedidos'),
          headers: _headers(), body: jsonEncode(pedido));
      return PostResult(res.statusCode == 200 || res.statusCode == 201, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<ListResult> listarPedidos(
      {String? estado, String? escenario}) async {
    try {
      final q = <String>[];
      if (estado != null) q.add('estado=$estado');
      if (escenario != null) q.add('escenario=$escenario');
      final qs = q.isEmpty ? '' : '?${q.join('&')}';
      final res = await http.get(Uri.parse('$baseUrl/pedidos$qs'), headers: _headers());
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  // ---- Cocina (cola) ----
  /// Comandas en cocina con su estado_cocina (recibida/preparando/lista/retirada),
  /// ordenadas por llegada (id ASC).
  static Future<ListResult> colaCocina() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/pedidos/cocina/cola'), headers: _headers());
      if (res.statusCode == 200) return ListResult(true, jsonDecode(res.body) as List, '');
      return ListResult(false, const [], _msg(res.body));
    } catch (e) {
      return ListResult(false, const [], '$e');
    }
  }

  /// Cambia el estado de cocina de una comanda (cocinero: recibida/preparando/lista;
  /// mesero: retirada).
  static Future<PostResult> cambiarEstadoCocina(int id, String estado) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/pedidos/$id/cocina'),
        headers: _headers(),
        body: jsonEncode({'estado_cocina': estado}),
      );
      return PostResult(res.statusCode == 200 || res.statusCode == 201, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<TokenResult> obtenerPedido(int id) async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/pedidos/$id'), headers: _headers());
      if (res.statusCode == 200) {
        return TokenResult(true, Map<String, dynamic>.from(jsonDecode(res.body)), '');
      }
      return TokenResult(false, null, _msg(res.body));
    } catch (e) {
      return TokenResult(false, null, '$e');
    }
  }

  static Future<PostResult> agregarItemsPedido(int id, List<Map<String, dynamic>> items) async {
    return _postAuth('/pedidos/$id/items', {'items': items});
  }

  static Future<PostResult> cobrarPedido(int id, int? idFormaPago,
      {List<Map<String, dynamic>>? pagos}) async {
    final body = <String, dynamic>{};
    if (pagos != null && pagos.isNotEmpty) {
      body['pagos'] = pagos;
    } else {
      body['id_forma_pago'] = idFormaPago;
    }
    return _postAuth('/pedidos/$id/cobrar', body);
  }

  /// Cobra UNA parte de la cuenta (pago incremental "parte a parte").
  /// + Regla de negocio: el pedido se cierra solo al pagar la última parte (suma
  ///   de pagos == total); si quedan pendientes, sigue 'abierta' y es retomable.
  static Future<PostResult> pagarPartePedido(int id, double monto, int? idFormaPago) async {
    return _postAuth('/pedidos/$id/pagar', {
      'monto': monto,
      if (idFormaPago != null) 'id_forma_pago': idFormaPago,
    });
  }

  static Future<PostResult> entregarPedido(int id) async {
    return _postAuth('/pedidos/$id/entregar', const {});
  }

  /// El cajero solicita anular un pedido/mesa abierta (guarda el motivo y
  /// notifica a superadmin/admin/encargado para que aprueben con su clave).
  static Future<PostResult> solicitarAnulacionPedido(int id, String motivo) async {
    return _postAuth('/pedidos/$id/solicitar-anulacion', {'motivo': motivo});
  }

  /// El aprobador (superadmin/admin/encargado) anula el pedido validando su
  /// contraseña. Devuelve el message (p. ej. 'Contraseña incorrecta.').
  static Future<PostResult> anularPedido(int id, String password) async {
    return _postAuth('/pedidos/$id/anular', {'password': password});
  }

  /// Authenticated POST (requires bearer token).
  static Future<PostResult> _postAuth(String path, Map<String, dynamic> body) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl$path'),
        headers: _headers(),
        body: jsonEncode(body),
      );
      return PostResult(res.statusCode == 200 || res.statusCode == 201, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<Map<String, dynamic>> getJson(String path) async {
    final res = await http.get(Uri.parse('$baseUrl$path'), headers: _headers());
    return Map<String, dynamic>.from(jsonDecode(res.body));
  }

  static Future<Map<String, dynamic>> getList(String path) => getJson(path);

  static Map<String, String> _headers() {
    final h = <String, String>{'Content-Type': 'application/json'};
    if (_token != null && _token!.isNotEmpty) {
      h['Authorization'] = 'Bearer $_token';
    }
    return h;
  }

  /// Headers solo de autenticación (sin Content-Type), para multipart/archivos.
  static Map<String, String> _authHeaders() {
    final h = <String, String>{};
    if (_token != null && _token!.isNotEmpty) {
      h['Authorization'] = 'Bearer $_token';
    }
    return h;
  }

  static Future<PostResult> _post(String path, Map<String, dynamic> body) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl$path'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      if (res.statusCode == 200) {
        return PostResult(true, _msg(res.body));
      }
      return PostResult(false, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static String _msg(String body) {
    // Devuelve SIEMPRE un texto presentable: el `message` del JSON si existe,
    // o un mensaje genérico. NUNCA el body crudo (JSON completo / HTML de nginx)
    // que ensucia los snackbars y no significa nada para el usuario.
    if (body.isEmpty) return 'Error.';
    try {
      final d = jsonDecode(body);
      if (d is Map<String, dynamic>) {
        // message directo
        final m = d['message'];
        if (m is String && m.trim().isNotEmpty) return m.trim();
        // message anidado ({error: {message}, ...}) o {statusCode: 4xx}
        if (m is Map && m['message'] is String) {
          final s = (m['message'] as String).trim();
          if (s.isNotEmpty) return s;
        }
        // error como string
        final e = d['error'];
        if (e is String && e.trim().isNotEmpty) return e.trim();
      }
      // si es un Map pero sin mensaje util, no volcar el body
      if (d is Map) return 'No se pudo completar la operación.';
    } catch (_) {
      // body no es JSON (HTML/404/etc.): mensaje genérico, nunca el crudo.
      return 'No se pudo completar la operación.';
    }
    return 'No se pudo completar la operación.';
  }

  // ===================== CAJA / TURNOS =====================

  static Future<MapResult> cajaActiva() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/caja/activo'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return MapResult(true, d is Map<String, dynamic> ? d : <String, dynamic>{}, '');
      }
      if (res.statusCode == 404 || res.body.contains('null')) {
        return MapResult(true, <String, dynamic>{}, '');
      }
      return MapResult(false, null, _msg(res.body));
    } catch (e) {
      return MapResult(false, null, '$e');
    }
  }

  static Future<MapResult> cajaAbrir(double efectivoInicial) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/caja/abrir'),
        headers: _headers(),
        body: jsonEncode({'efectivo_inicial': efectivoInicial}),
      );
      if (res.statusCode == 201 || res.statusCode == 200) {
        return MapResult(true, jsonDecode(res.body) as Map<String, dynamic>, '');
      }
      return MapResult(false, null, _msg(res.body));
    } catch (e) {
      return MapResult(false, null, '$e');
    }
  }

  static Future<MapResult> cajaArqueo(int idTurno) async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/caja/$idTurno/arqueo'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        return MapResult(true, jsonDecode(res.body) as Map<String, dynamic>, '');
      }
      return MapResult(false, null, _msg(res.body));
    } catch (e) {
      return MapResult(false, null, '$e');
    }
  }

  static Future<MapResult> cajaCerrar(int idTurno, double efectivoFinal,
      double propinaEfectivo, double propinaOtros) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/caja/$idTurno/cerrar'),
        headers: _headers(),
        body: jsonEncode({
          'efectivo_final': efectivoFinal,
          'propina_efectivo': propinaEfectivo,
          'propina_otros': propinaOtros,
        }),
      );
      if (res.statusCode == 201 || res.statusCode == 200) {
        return MapResult(true, jsonDecode(res.body) as Map<String, dynamic>, '');
      }
      return MapResult(false, null, _msg(res.body));
    } catch (e) {
      return MapResult(false, null, '$e');
    }
  }

  static Future<PostResult> cajaEgreso(int idTurno, String concepto, double monto) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/caja/movimiento/egreso'),
        headers: _headers(),
        body: jsonEncode({'id_turno': idTurno, 'concepto': concepto, 'monto': monto}),
      );
      if (res.statusCode == 201 || res.statusCode == 200) {
        return PostResult(true, '');
      }
      return PostResult(false, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> cajaIngreso(int idTurno, String concepto, double monto, int autorizadoPor) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/caja/movimiento/ingreso'),
        headers: _headers(),
        body: jsonEncode({
          'id_turno': idTurno,
          'concepto': concepto,
          'monto': monto,
          'autorizado_por': autorizadoPor,
        }),
      );
      if (res.statusCode == 201 || res.statusCode == 200) {
        return PostResult(true, '');
      }
      return PostResult(false, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<PostResult> cajaPagarPropina(String fechaPago, double montoEfectivo,
      double montoOtros, int? turnosDesde, int? turnosHasta, String notas) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/caja/propina/pago'),
        headers: _headers(),
        body: jsonEncode({
          'fecha_pago': fechaPago,
          'monto_efectivo': montoEfectivo,
          'monto_otros': montoOtros,
          'turnos_desde': turnosDesde,
          'turnos_hasta': turnosHasta,
          'notas': notas,
        }),
      );
      if (res.statusCode == 201 || res.statusCode == 200) {
        return PostResult(true, '');
      }
      return PostResult(false, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  static Future<ListResult> listarUsuarios() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/auth/usuarios'), headers: _headers());
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  static Future<ListResult> cajaMovimientos(int idTurno) async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/caja/movimiento/$idTurno'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  static Future<ListResult> cajaPagosPropina() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/caja/propina/pagos'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  /// Lista todos los turnos de caja (más reciente primero).
  static Future<ListResult> cajaTurnos() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/caja/turnos'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  /// Ventas (comandas cobradas) de un turno específico, con sus ítems.
  static Future<ListResult> obtenerVentasTurno(int idTurno) async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/ventas?id_turno=$idTurno'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  /// Ventas (comandas) de un rango de fechas (por semana/mes/período).
  static Future<ListResult> obtenerVentasPeriodo(String desde, String hasta) async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/ventas?desde=$desde&hasta=$hasta&limit=2000'),
        headers: _headers(),
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        return ListResult(true, (d is List ? d : []).cast<Map<String, dynamic>>(), '');
      }
      return ListResult(false, [], _msg(res.body));
    } catch (e) {
      return ListResult(false, [], '$e');
    }
  }

  /// Clasifica manualmente un comprobante (transferencia / proveedor / auto).
  static Future<(bool, String)> clasificarComprobante(
      int comprobanteId, String? tipo) async {
    try {
      final res = await http.patch(
        Uri.parse('$baseUrl/resumenes/clasificar-comprobante'),
        headers: {..._headers(), 'Content-Type': 'application/json'},
        body: jsonEncode({'comprobanteId': comprobanteId, 'tipo': tipo}),
      );
      if (res.statusCode == 200) {
        final d = Map<String, dynamic>.from(jsonDecode(res.body));
        return (d['ok'] == true, (d['mensaje'] ?? '').toString());
      }
      return (false, _msg(res.body));
    } catch (e) {
      return (false, '$e');
    }
  }

  /// Anula una venta (conserva el registro, lo excluye de totales). Requiere ventas:eliminar.
  static Future<PostResult> anularVenta(int id, {String? motivo}) async {
    try {
      final res = await http.patch(
        Uri.parse('$baseUrl/ventas/$id/anular'),
        headers: _headers(),
        body: jsonEncode({'motivo': (motivo == null || motivo.trim().isEmpty) ? null : motivo.trim()}),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }

  /// Elimina físicamente una venta. SOLO superadmin (lo valida el backend).
  static Future<PostResult> eliminarVenta(int id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/ventas/$id'),
        headers: _headers(),
      );
      return PostResult(res.statusCode == 200, _msg(res.body));
    } catch (e) {
      return PostResult(false, '$e');
    }
  }
}

class MapResult {
  final bool ok;
  final Map<String, dynamic>? data;
  final String message;
  MapResult(this.ok, this.data, this.message);
}