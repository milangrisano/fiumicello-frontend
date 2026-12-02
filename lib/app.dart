import 'package:material_ui/material_ui.dart';
import 'core/data/api_client.dart';
import 'core/theme/app_themes.dart';
import 'core/theme/theme_controller.dart';
import 'navigation/app_shell.dart';
import 'views/login_view.dart';
import 'views/register_view.dart';
import 'views/cambiar_contrasena_view.dart';
import 'views/carta/carta_view.dart';

/// Root widget. Clean, explicit named routes.
///   /         -> public carte (CartaView) — the restaurant menu
///   /login    -> LoginView
///   /register -> RegisterView
///   /app      -> AppShell (authenticated)
///
/// The public root shows the menu; a login/FAB lets a user go into the app.
class FiumicelloApp extends StatelessWidget {
  const FiumicelloApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Carga la preferencia de tema una sola vez al arrancar.
    ThemeController.instance.load();
    return AnimatedBuilder(
      animation: ThemeController.instance,
      builder: (context, _) {
        final ctrl = ThemeController.instance;
        // Listener global: cada interacción del usuario (toque/ratón/teclado/
        // scroll) reinicia el contador de inactividad. Solo actúa si hay sesión
        // (el timer de inactividad está corriendo); en la vista pública es no-op.
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => ApiClient.registrarActividad(),
          onPointerMove: (_) => ApiClient.registrarActividad(),
          onPointerSignal: (_) => ApiClient.registrarActividad(),
          onPointerUp: (_) => ApiClient.registrarActividad(),
          child: MaterialApp(
            title: 'Fiumicello',
            debugShowCheckedModeBanner: false,
            navigatorKey: ApiClient.navigatorKey,
            theme: buildLightTheme(),
            darkTheme: buildDarkTheme(),
            themeMode: ctrl.mode,
            initialRoute: '/',
            routes: {
              '/': (_) => const HomeView(),
              '/login': (_) => const LoginView(),
              '/register': (_) => const RegisterView(),
              '/app': (_) => const AppShell(),
              '/cambiar-contrasena': (_) => const CambiarContrasenaView(),
            },
            onGenerateRoute: (settings) {
              // Unknown route -> home (public carte).
              return MaterialPageRoute(builder: (_) => const HomeView());
            },
          ),
        );
      },
    );
  }
}

/// The public root: shows the carte. Offers access to login / the app.
class HomeView extends StatefulWidget {
  const HomeView({super.key});

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  bool _logged = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    await ApiClient.restoreSession();
    if (mounted) {
      setState(() => _logged = ApiClient.isLoggedIn);
    }
  }

  Future<void> _go(BuildContext context) async {
    await ApiClient.restoreSession();
    if (context.mounted) {
      Navigator.of(context)
          .pushReplacementNamed(ApiClient.isLoggedIn ? '/app' : '/login');
    }
  }

  @override
  Widget build(BuildContext context) {
    // In the public home, a small top-right action (not a floating overlay over
    // the menu content) to enter: 'Ingresar' if not logged, 'Ir a la app' if so.
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: () => _go(context),
              icon: Icon(_logged ? Icons.dashboard : Icons.login, size: 18),
              label: Text(_logged ? 'Ir a la app' : 'Ingresar'),
            ),
          ),
        ],
      ),
      body: const SafeArea(child: CartaView()),
    );
  }
}