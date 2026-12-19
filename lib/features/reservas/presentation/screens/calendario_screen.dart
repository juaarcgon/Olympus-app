// Pantalla de calendario y reservas (Servicio_Reservas).
//
// Permite al Usuario navegar por el calendario, elegir un día y:
//
//   - Ver el PLAN DE ENTRENAMIENTO del día (lista ordenada de actividades) en
//     una tarjeta de cabecera; si no hay plan, muestra "Sin entrenamiento
//     asignado" (Req 8.1).
//   - Ver las FRANJAS horarias (Clases) de ese día, cada una con su hora
//     (HH:mm), monitor, aforo "confirmadas/aforo", el estado de la reserva del
//     Usuario (confirmada / en espera posición N / sin reserva) y un botón
//     Reservar o Cancelar según corresponda (Req 8.3, 8.5, 8.7).
//   - Cada franja es expandible y muestra la lista de apuntados (nombre
//     apellidos + plaza confirmada / posición en lista de espera) a todos los
//     Usuarios, mediante la RPC `apuntados_clase` (migración 0014).
//   - Una vez empezada la franja no se puede reservar ni cancelar.
//
// Además, SOLO el superadministrador dispone de controles de GESTIÓN (Req 8.1,
// 8.2): un botón flotante para "Añadir franja", "Generar franjas 17–20h" y
// "Editar plan del día", y en cada franja acciones de editar/eliminar. El
// Usuario normal nunca ve ninguno de estos controles. Todas las operaciones de
// gestión reflejan estados de carga, muestran notificaciones en español
// (verde para éxito, rojo para error) derivadas de `Failure.mensaje` y
// refrescan la vista tras completarse con éxito.
//
// Los estados de carga y error se reflejan con un indicador de progreso y
// notificaciones flotantes arriba a la derecha derivadas de `Failure.mensaje`;
// nunca se muestran trazas técnicas. Al reservar/cancelar con éxito se muestra
// una notificación verde y se refresca la vista.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:table_calendar/table_calendar.dart';

import '../../../../core/config/constants.dart';
import '../../../../core/notifications/push_notifications.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/utils/gym_timezone.dart';
import '../../../../shared/widgets/widgets.dart';
import '../../../bono/presentation/providers/providers.dart';
import '../../../configuracion/configuracion_providers.dart';
import '../../../mis_clases/mis_clases_screen.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../domain/entities/apuntado.dart';
import '../../domain/entities/clase.dart';
import '../../domain/entities/entrenamiento_dia.dart';
import '../../domain/entities/ocupacion_dia.dart';
import '../providers/dia_reservas_view.dart';
import '../providers/reservas_providers.dart';

/// Pantalla del calendario con el plan del día y las franjas reservables.
class CalendarioScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla del calendario.
  const CalendarioScreen({super.key});

  @override
  ConsumerState<CalendarioScreen> createState() => _CalendarioScreenState();
}

/// Cada cuánto se recarga el día en segundo plano para ver las reservas que
/// hacen otros socios (no llegan avisos de ellas a este dispositivo).
const Duration _intervaloRecarga = Duration(seconds: 30);

class _CalendarioScreenState extends ConsumerState<CalendarioScreen>
    with WidgetsBindingObserver {
  /// Recarga periódica del día mientras la app está en primer plano.
  Timer? _temporizadorRecarga;

  /// Mes/día enfocado actualmente en el calendario (controla el mes visible).
  DateTime _focusedDay = DateTime.now();

  /// Primer y último día navegables del calendario (ventana de ±1 año).
  late final DateTime _firstDay;
  late final DateTime _lastDay;

  /// Suscripción a las notificaciones push recibidas o pulsadas.
  StreamSubscription<Map<String, dynamic>>? _avisosPush;

  @override
  void initState() {
    super.initState();
    final hoy = DateTime.now();
    _firstDay = DateTime(hoy.year - 1, hoy.month, hoy.day);
    _lastDay = DateTime(hoy.year + 1, hoy.month, hoy.day);

    // Al conseguir plaza desde la lista de espera, la reserva y el saldo han
    // cambiado en el servidor: se refresca la vista sin que el Usuario tenga
    // que hacer nada.
    _avisosPush = PushNotifications.avisos.listen((datos) {
      if (!mounted || datos['tipo'] != kAvisoPlazaConseguida) return;
      ref.read(diaReservasProvider.notifier).refrescar();
      ref.invalidate(saldoBonoProvider);
      ref.invalidate(profileNotifierProvider);
    });

    WidgetsBinding.instance.addObserver(this);
    _iniciarRecargaPeriodica();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _temporizadorRecarga?.cancel();
    _avisosPush?.cancel();
    super.dispose();
  }

  /// Al volver a la app se recarga en el acto (en segundo plano podían haber
  /// cambiado las reservas); al salir se detiene la recarga periódica.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _recargarEnSegundoPlano();
      _iniciarRecargaPeriodica();
    } else if (state == AppLifecycleState.paused) {
      _temporizadorRecarga?.cancel();
      _temporizadorRecarga = null;
    }
  }

  void _iniciarRecargaPeriodica() {
    _temporizadorRecarga?.cancel();
    _temporizadorRecarga = Timer.periodic(
      _intervaloRecarga,
      (_) => _recargarEnSegundoPlano(),
    );
  }

  /// Recarga silenciosa: si falla, la pantalla conserva lo que mostraba.
  void _recargarEnSegundoPlano() {
    if (!mounted) return;
    // El saldo y la caducidad del bono pueden cambiar sin que el Usuario haga
    // nada (el administrador le carga el bono): se refresca el indicador de la
    // barra superior junto con el día. Al invalidar, Riverpod conserva el valor
    // anterior hasta que llega el nuevo, así que no parpadea.
    ref.invalidate(saldoBonoProvider);
    ref.invalidate(profileNotifierProvider);
    ref.invalidate(misClasesProvider);
    ref.invalidate(reservasAbiertasHastaProvider);
    unawaited(
      ref.read(diaReservasProvider.notifier).recargar(mostrarError: false),
    );
  }

  /// Traduce un error a un mensaje legible en español.
  String _mensajeDeError(Object error) {
    if (error is Failure) return error.mensaje;
    return 'Ha ocurrido un error. Inténtalo de nuevo.';
  }

  /// Muestra una notificación de ÉXITO (verde).
  void _mostrarExito(String mensaje) {
    if (!mounted) return;
    AppNotifications.exito(context, mensaje);
  }

  /// Muestra una notificación de ERROR (rojo).
  void _mostrarError(String mensaje) {
    if (!mounted) return;
    AppNotifications.error(context, mensaje);
  }

  /// Reserva una plaza en la franja [claseId] y notifica el desenlace.
  Future<void> _reservar(String claseId) async {
    try {
      final resultado = await ref
          .read(diaReservasProvider.notifier)
          .reservar(claseId);
      if (!mounted) return;
      if (resultado.esConfirmada) {
        _mostrarExito(
          resultado.cobrar
              ? 'Reserva confirmada. Esta clase no sale de tu bono: se te cobrará en el gimnasio.'
              : 'Reserva confirmada',
        );
      } else {
        // Es el momento en que el aviso tiene sentido: se pide aquí el permiso
        // de notificaciones, no al abrir la app.
        final avisaremos = await PushNotifications.pedirPermiso();
        if (!mounted) return;
        _mostrarExito(
          'Aforo completo: estás en lista de espera (posición '
          '${resultado.posicion}).'
          '${avisaremos ? ' Te avisaremos si queda una plaza libre.' : ''}',
        );
      }
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object {
      _mostrarError('Ha ocurrido un error. Inténtalo de nuevo.');
    }
  }

  /// Cancela la reserva del Usuario en la franja [claseId] y lo notifica.
  ///
  /// Si la cancelación haría perder la clase del bono (reserva confirmada con
  /// menos de 2 h de antelación, Req 8.8), pide antes confirmación explícita.
  Future<void> _cancelar(String claseId) async {
    final franja = ref
        .read(diaReservasProvider)
        .asData
        ?.value
        .franjas
        .where((f) => f.clase.id == claseId)
        .firstOrNull;
    final antelacion =
        ref.read(cancelacionMinutosProvider).asData?.value ??
        kCancelacionMinutosPorDefecto;
    if (franja != null &&
        franja.cancelarSinDevolucion(antelacionMinutos: antelacion)) {
      final confirmado = await _confirmarCancelacionSinDevolucion(
        franja.clase,
        antelacion,
      );
      if (confirmado != true || !mounted) return;
    }

    try {
      await ref.read(diaReservasProvider.notifier).cancelar(claseId);
      _mostrarExito('Reserva cancelada');
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object {
      _mostrarError('Ha ocurrido un error. Inténtalo de nuevo.');
    }
  }

  /// Avisa de que cancelar ahora la clase [clase] no devuelve la clase al bono
  /// y devuelve `true` si el Usuario confirma la cancelación.
  Future<bool?> _confirmarCancelacionSinDevolucion(
    Clase clase,
    int antelacionMinutos,
  ) {
    final h = clase.horario.hour.toString().padLeft(2, '0');
    final m = clase.horario.minute.toString().padLeft(2, '0');
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Vas a perder la clase'),
        content: Text(
          'Faltan menos de ${formatearAntelacion(antelacionMinutos)} para la '
          'clase de las '
          '$h:$m. Si cancelas ahora, la plaza se libera pero la clase no se '
          'devuelve a tu bono.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Mantener reserva'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Cancelar igualmente'),
          ),
        ],
      ),
    );
  }

  // --- Gestión del superadministrador (Req 8.1, 8.2) --------------------------

  /// Combina la fecha del día seleccionado con una hora [hora] interpretada
  /// como hora del gimnasio (Europe/Madrid) y devuelve el instante en UTC.
  ///
  /// Así la hora que elige el superadministrador es siempre la hora española
  /// real; la conversión a UTC (que es lo que almacena el backend) la resuelve
  /// la zona horaria del gimnasio con el cambio verano/invierno automático.
  DateTime _combinarFechaHora(TimeOfDay hora) {
    final dia = ref.read(diaSeleccionadoProvider);
    return horaGimnasioAUtc(
      dia.year,
      dia.month,
      dia.day,
      hora.hour,
      hora.minute,
    );
  }

  /// Abre el diálogo de rango para generar una o varias franjas de una hora y
  /// las crea (Req 8.1).
  ///
  /// Un rango de 10:00 a 12:00 crea dos franjas (10–11 y 11–12), cada una con
  /// el monitor indicado. Las franjas se crean de forma independiente: si
  /// alguna falla (p. ej. ya existe), el resto se crean igualmente y se informa
  /// del resumen.
  Future<void> _anadirFranja() async {
    final datos = await showDialog<_DatosFranja>(
      context: context,
      builder: (_) => const _RangoFranjasDialog(),
    );
    if (datos == null || !mounted) return;

    final notifier = ref.read(diaReservasProvider.notifier);
    var creadas = 0;
    var omitidas = 0;
    for (final franja in datos.franjas) {
      try {
        await notifier.crearFranja(
          horario: _combinarFechaHora(franja.hora),
          aforo: datos.aforo,
          monitor: franja.monitor,
        );
        creadas++;
      } on Failure {
        omitidas++;
      } on Object {
        omitidas++;
      }
    }
    if (!mounted) return;
    if (omitidas == 0) {
      _mostrarExito(creadas == 1 ? 'Clase creada' : '$creadas clases creadas');
    } else {
      _mostrarError(
        'Clases creadas: $creadas · no creadas: $omitidas '
        '(ya había clase a esa hora o hubo un error)',
      );
    }
  }

  /// Abre el diálogo de edición de una franja ya existente y la actualiza
  /// (Req 8.1). Los campos se prellenan con los valores actuales de la Clase.
  Future<void> _editarFranja(Clase clase) async {
    final datos = await showDialog<_DatosEdicionFranja>(
      context: context,
      builder: (_) => _EditarFranjaDialog(claseInicial: clase),
    );
    if (datos == null || !mounted) return;
    try {
      await ref
          .read(diaReservasProvider.notifier)
          .editarFranja(
            clase.id,
            horario: _combinarFechaHora(datos.hora),
            aforo: datos.aforo,
            monitor: datos.monitor,
          );
      _mostrarExito('Clase actualizada');
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object {
      _mostrarError('Ha ocurrido un error. Inténtalo de nuevo.');
    }
  }

  /// Pide confirmación y elimina la franja [clase] del día (Req 8.1).
  Future<void> _eliminarFranja(Clase clase) async {
    final h = clase.horario.hour.toString().padLeft(2, '0');
    final m = clase.horario.minute.toString().padLeft(2, '0');
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar franja'),
        content: Text(
          '¿Seguro que quieres eliminar la franja de las $h:$m? '
          'Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmado != true || !mounted) return;
    try {
      await ref.read(diaReservasProvider.notifier).eliminarFranja(clase.id);
      _mostrarExito('Franja eliminada');
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object {
      _mostrarError('Ha ocurrido un error. Inténtalo de nuevo.');
    }
  }

  /// Abre el diálogo de edición del plan del día y lo guarda (Req 8.1, 8.2).
  ///
  /// Prellena el editor con el plan actual (una actividad por línea) si existe.
  Future<void> _editarPlan(EntrenamientoDia? planActual) async {
    final actividades = await showDialog<List<String>>(
      context: context,
      builder: (_) => _PlanDialog(actividades: planActual?.actividades),
    );
    if (actividades == null || !mounted) return;
    try {
      await ref.read(diaReservasProvider.notifier).guardarPlan(actividades);
      _mostrarExito('Plan del día guardado');
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object {
      _mostrarError('Ha ocurrido un error. Inténtalo de nuevo.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final diaSeleccionado = ref.watch(diaSeleccionadoProvider);
    final estadoDia = ref.watch(diaReservasProvider);
    // El superadministrador ve la lista nominal de apuntados (Req 8.2).
    final esSuperadmin = ref
        .watch(profileNotifierProvider)
        .maybeWhen(data: (p) => p.esSuperadmin, orElse: () => false);

    // El plan actual del día (si la vista ya está cargada) se usa para
    // prellenar el editor de plan desde el menú de gestión (Req 8.1).
    final planActual = estadoDia.asData?.value.plan;

    // Semáforo del mes visible. `.value` conserva el último dato mientras se
    // recarga, para que los puntos no parpadeen.
    final ocupacion =
        ref
            .watch(
              ocupacionMesProvider(
                DateTime(_focusedDay.year, _focusedDay.month),
              ),
            )
            .value ??
        const <DateTime, EstadoOcupacionDia>{};

    return Scaffold(
      appBar: AppBar(
        title: const Text('Calendario'),
        actions: const [_IndicadorSaldoBono()],
      ),
      // Controles de GESTIÓN del superadministrador (Req 8.1, 8.2). El Usuario
      // normal no ve ningún botón de acción flotante.
      floatingActionButton: esSuperadmin
          ? _MenuGestionAdmin(
              onAnadirFranja: _anadirFranja,
              onEditarPlan: () => _editarPlan(planActual),
            )
          : null,
      body: Column(
        children: [
          _Calendario(
            firstDay: _firstDay,
            lastDay: _lastDay,
            focusedDay: _focusedDay,
            diaSeleccionado: diaSeleccionado,
            ocupacion: ocupacion,
            onPageChanged: (focusedDay) =>
                setState(() => _focusedDay = focusedDay),
            onDaySelected: (selectedDay, focusedDay) {
              setState(() => _focusedDay = focusedDay);
              ref
                  .read(diaSeleccionadoProvider.notifier)
                  .seleccionar(selectedDay);
            },
          ),
          const Divider(height: 1),
          Expanded(
            child: estadoDia.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => _ErrorDia(
                mensaje: _mensajeDeError(error),
                onReintentar: () =>
                    ref.read(diaReservasProvider.notifier).refrescar(),
              ),
              data: (vista) => _ContenidoDia(
                vista: vista,
                onRecargar: () =>
                    ref.read(diaReservasProvider.notifier).recargar(),
                esSuperadmin: esSuperadmin,
                onReservar: _reservar,
                onCancelar: _cancelar,
                onEditarFranja: _editarFranja,
                onEliminarFranja: _eliminarFranja,
                onEditarPlan: _editarPlan,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Indicador del saldo de clases del bono en la barra superior.
///
/// Observa [saldoBonoProvider] y muestra cuántas clases le quedan al Usuario.
/// Como el notifier de reservas invalida ese provider tras cada reserva o
/// cancelación, el número se actualiza al instante sin salir de la pantalla
/// (Req 4.1). Mientras carga o si falla, no ocupa espacio visible.
class _IndicadorSaldoBono extends ConsumerWidget {
  const _IndicadorSaldoBono();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Quien paga por clase no tiene bono: se indica en lugar del saldo.
    final perfil = ref.watch(profileNotifierProvider).asData?.value;
    final esSuelto = perfil?.esSuelto ?? false;
    final caducaEl = perfil?.bonoCaducaEl;
    if (!esSuelto && perfil != null && perfil.bonoCaducado) {
      return Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Center(
          child: Tooltip(
            message:
                'Tu bono caducó el ${formatearFechaCaducidad(caducaEl!)}. '
                'Las clases se cobran aparte.',
            child: Chip(
              avatar: Icon(
                Icons.event_busy_outlined,
                size: 18,
                color: Theme.of(context).colorScheme.error,
              ),
              label: const Text('Bono caducado'),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ),
      );
    }
    if (esSuelto) {
      return const Padding(
        padding: EdgeInsets.only(right: 12),
        child: Center(
          child: Chip(
            avatar: Icon(Icons.payments_outlined, size: 18),
            label: Text('Por clase'),
            visualDensity: VisualDensity.compact,
          ),
        ),
      );
    }

    final saldo = ref.watch(saldoBonoProvider);
    return saldo.maybeWhen(
      data: (clases) => Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Center(
          child: Chip(
            avatar: const Icon(Icons.confirmation_number_outlined, size: 18),
            label: Text(
              caducaEl == null
                  ? '$clases'
                  : '$clases · hasta '
                        '${caducaEl.day.toString().padLeft(2, '0')}/'
                        '${caducaEl.month.toString().padLeft(2, '0')}',
            ),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ),
      orElse: () => const SizedBox.shrink(),
    );
  }
}

/// Color del punto del semáforo para cada estado de ocupación del día.
Color _colorSemaforo(EstadoOcupacionDia estado) => switch (estado) {
  EstadoOcupacionDia.libre => Colors.green,
  EstadoOcupacionDia.parcial => Colors.amber,
  EstadoOcupacionDia.completo => Colors.red,
};

/// Calendario mensual para elegir el día (table_calendar).
///
/// Bajo cada día con clases por empezar dibuja un punto de semáforo: verde si
/// está libre, amarillo si está parcialmente ocupado y rojo si está completo.
class _Calendario extends StatelessWidget {
  const _Calendario({
    required this.firstDay,
    required this.lastDay,
    required this.focusedDay,
    required this.diaSeleccionado,
    required this.ocupacion,
    required this.onDaySelected,
    required this.onPageChanged,
  });

  final DateTime firstDay;
  final DateTime lastDay;
  final DateTime focusedDay;
  final DateTime diaSeleccionado;

  /// Estado de ocupación por día (clave `DateTime.utc(a, m, d)`).
  final Map<DateTime, EstadoOcupacionDia> ocupacion;
  final OnDaySelected onDaySelected;
  final void Function(DateTime focusedDay) onPageChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TableCalendar<EstadoOcupacionDia>(
          firstDay: firstDay,
          lastDay: lastDay,
          focusedDay: focusedDay,
          // Formato europeo de España: semana de lunes a domingo y textos
          // (meses y días) en español.
          locale: 'es_ES',
          startingDayOfWeek: StartingDayOfWeek.monday,
          availableGestures: AvailableGestures.horizontalSwipe,
          headerStyle: const HeaderStyle(formatButtonVisible: false),
          selectedDayPredicate: (day) => isSameDay(day, diaSeleccionado),
          onDaySelected: onDaySelected,
          onPageChanged: onPageChanged,
          eventLoader: (day) {
            final estado =
                ocupacion[DateTime.utc(day.year, day.month, day.day)];
            return estado == null ? const [] : [estado];
          },
          calendarBuilders: CalendarBuilders<EstadoOcupacionDia>(
            markerBuilder: (context, day, events) {
              if (events.isEmpty) return null;
              return Positioned(
                bottom: 4,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _colorSemaforo(events.first),
                  ),
                ),
              );
            },
          ),
        ),
        const _LeyendaSemaforo(),
      ],
    );
  }
}

/// Leyenda de los colores del semáforo bajo el calendario.
class _LeyendaSemaforo extends StatelessWidget {
  const _LeyendaSemaforo();

  @override
  Widget build(BuildContext context) {
    final estilo = Theme.of(context).textTheme.bodySmall;

    Widget item(EstadoOcupacionDia estado, String texto) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _colorSemaforo(estado),
          ),
        ),
        const SizedBox(width: 4),
        Text(texto, style: estilo),
      ],
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 16,
        children: [
          item(EstadoOcupacionDia.libre, 'Libre'),
          item(EstadoOcupacionDia.parcial, 'Parcial'),
          item(EstadoOcupacionDia.completo, 'Completo'),
        ],
      ),
    );
  }
}

/// Contenido del día: plan de entrenamiento y lista de franjas horarias.
class _ContenidoDia extends StatelessWidget {
  const _ContenidoDia({
    required this.vista,
    required this.onRecargar,
    required this.esSuperadmin,
    required this.onReservar,
    required this.onCancelar,
    required this.onEditarFranja,
    required this.onEliminarFranja,
    required this.onEditarPlan,
  });

  final DiaReservasView vista;

  /// Recarga el día al deslizar hacia abajo.
  final Future<void> Function() onRecargar;
  final bool esSuperadmin;
  final Future<void> Function(String claseId) onReservar;
  final Future<void> Function(String claseId) onCancelar;

  /// Abre la edición de la franja indicada (solo superadministrador, Req 8.1).
  final Future<void> Function(Clase clase) onEditarFranja;

  /// Elimina la franja indicada con confirmación (solo superadmin, Req 8.1).
  final Future<void> Function(Clase clase) onEliminarFranja;

  /// Abre la edición del plan del día (solo superadministrador, Req 8.1, 8.2).
  final Future<void> Function(EntrenamientoDia? plan) onEditarPlan;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRecargar,
      child: _listaDelDia(context),
    );
  }

  Widget _listaDelDia(BuildContext context) {
    return ListView(
      // Siempre desplazable para que funcione deslizar hacia abajo aunque el
      // contenido quepa en pantalla.
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        _PlanDelDia(
          plan: vista.plan,
          esSuperadmin: esSuperadmin,
          onEditarPlan: onEditarPlan,
        ),
        const SizedBox(height: 16),
        Text('Clases del día', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (vista.franjas.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: Text('No hay clases programadas este día')),
          )
        else
          ...vista.franjas.map(
            (franja) => _FranjaCard(
              key: ValueKey(franja.clase.id),
              franja: franja,
              esSuperadmin: esSuperadmin,
              onReservar: onReservar,
              onCancelar: onCancelar,
              onEditarFranja: onEditarFranja,
              onEliminarFranja: onEliminarFranja,
            ),
          ),
      ],
    );
  }
}

/// Tarjeta de cabecera con el plan de entrenamiento del día (Req 8.1).
class _PlanDelDia extends StatelessWidget {
  const _PlanDelDia({
    required this.plan,
    required this.esSuperadmin,
    required this.onEditarPlan,
  });

  final EntrenamientoDia? plan;

  /// Si el Usuario actual es superadministrador (muestra el botón de edición).
  final bool esSuperadmin;

  /// Abre la edición del plan del día (solo superadministrador, Req 8.1, 8.2).
  final Future<void> Function(EntrenamientoDia? plan) onEditarPlan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actividades = plan?.actividades ?? const <String>[];
    final tienePlan = actividades.isNotEmpty;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.fitness_center),
                const SizedBox(width: 8),
                Text(
                  'Entrenamiento del día',
                  style: theme.textTheme.titleMedium,
                ),
                // Edición del plan del día (solo superadministrador, Req 8.2).
                if (esSuperadmin) ...[
                  const Spacer(),
                  IconButton(
                    tooltip: 'Editar plan del día',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => onEditarPlan(plan),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (!tienePlan)
              const Text('Sin entrenamiento asignado')
            else
              ...List.generate(actividades.length, (i) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${i + 1}. '),
                      Expanded(child: Text(actividades[i])),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

/// Tarjeta de una franja horaria (Clase) con la acción de reserva/cancelación.
///
/// La tarjeta es expandible para todos los Usuarios y muestra la lista de
/// apuntados; las acciones de gestión solo aparecen al superadministrador.
class _FranjaCard extends ConsumerWidget {
  const _FranjaCard({
    super.key,
    required this.franja,
    required this.esSuperadmin,
    required this.onReservar,
    required this.onCancelar,
    required this.onEditarFranja,
    required this.onEliminarFranja,
  });

  final FranjaReserva franja;
  final bool esSuperadmin;
  final Future<void> Function(String claseId) onReservar;
  final Future<void> Function(String claseId) onCancelar;

  /// Abre la edición de esta franja (solo superadministrador, Req 8.1).
  final Future<void> Function(Clase clase) onEditarFranja;

  /// Elimina esta franja con confirmación (solo superadministrador, Req 8.1).
  final Future<void> Function(Clase clase) onEliminarFranja;

  /// Formatea la hora de la Clase como "HH:mm".
  String _hora(Clase clase) {
    final h = clase.horario.hour.toString().padLeft(2, '0');
    final m = clase.horario.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Texto del estado de la reserva del Usuario en esta franja.
  String _estadoReserva() {
    if (franja.tengoConfirmada) return 'Reserva confirmada';
    if (franja.tengoEspera) {
      return 'En lista de espera (posición ${franja.miReserva?.posicion})';
    }
    return 'Sin reserva';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final clase = franja.clase;
    final aforoTexto = '${franja.confirmadas}/${clase.aforo}';

    final cabecera = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(_hora(clase), style: theme.textTheme.titleLarge),
            const Spacer(),
            Chip(
              label: Text('Aforo $aforoTexto'),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text('Monitor: ${clase.monitor}'),
        const SizedBox(height: 4),
        Text(_estadoReserva(), style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        _AccionReserva(
          franja: franja,
          onReservar: onReservar,
          onCancelar: onCancelar,
        ),
      ],
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _FranjaExpandible(
          clase: clase,
          cabecera: cabecera,
          esSuperadmin: esSuperadmin,
          onEditarFranja: onEditarFranja,
          onEliminarFranja: onEliminarFranja,
        ),
      ),
    );
  }
}

/// Nombres de los meses en español, para los textos de apertura de reservas.
const List<String> _nombresMeses = [
  'enero',
  'febrero',
  'marzo',
  'abril',
  'mayo',
  'junio',
  'julio',
  'agosto',
  'septiembre',
  'octubre',
  'noviembre',
  'diciembre',
];

/// Botón de Reservar/Cancelar según el estado de la reserva del Usuario.
class _AccionReserva extends ConsumerWidget {
  const _AccionReserva({
    required this.franja,
    required this.onReservar,
    required this.onCancelar,
  });

  final FranjaReserva franja;
  final Future<void> Function(String claseId) onReservar;
  final Future<void> Function(String claseId) onCancelar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final claseId = franja.clase.id;

    // La franja ya empezó o terminó: no se puede reservar NI cancelar (mismo
    // criterio que las RPC `reservar_clase` y `cancelar_reserva`, migraciones
    // 0012 y 0013). Solo se informa del estado.
    if (franja.yaEmpezada) {
      final String texto;
      if (franja.sinReserva) {
        texto = 'Reserva no disponible';
      } else if (franja.yaTerminada) {
        texto = 'Clase finalizada';
      } else {
        texto = 'Clase en curso';
      }
      return Align(alignment: Alignment.centerRight, child: Text(texto));
    }

    // Con reserva (confirmada o en espera) y la clase aún no ha empezado:
    // ofrecer Cancelar (Req 8.7, 8.11).
    if (!franja.sinReserva) {
      return Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton.icon(
          onPressed: () => onCancelar(claseId),
          icon: const Icon(Icons.cancel_outlined),
          label: const Text('Cancelar'),
        ),
      );
    }

    // Las reservas se abren por bloques de 2 semanas (migración 0032): las
    // clases de un bloque aún cerrado se ven, pero quedan bloqueadas hasta el
    // domingo anterior a la hora que fija el servidor. Él indica hasta qué día está
    // abierto; si no se ha podido leer, no se bloquea y decide el servidor.
    final abiertoHasta = ref.watch(reservasAbiertasHastaProvider).asData?.value;
    final horaApertura = ref.watch(reservasHoraAperturaProvider).asData?.value;
    if (abiertoHasta != null) {
      final horario = franja.clase.horario;
      final dia = DateTime.utc(horario.year, horario.month, horario.day);
      final limite = DateTime.utc(
        abiertoHasta.year,
        abiertoHasta.month,
        abiertoHasta.day,
      );
      if (dia.isAfter(limite)) {
        // El primer bloque cerrado se abre el domingo del último día abierto;
        // cada bloque siguiente, 14 días después.
        final bloques = (dia.difference(limite).inDays / 14).ceil();
        final apertura = limite.add(Duration(days: (bloques - 1) * 14));
        return Align(
          alignment: Alignment.centerRight,
          child: Tooltip(
            message: horaApertura == null
                ? 'Se abre el domingo'
                : 'Se abre el domingo a las $horaApertura',
            child: FilledButton.icon(
              onPressed: null,
              icon: const Icon(Icons.lock_outline),
              label: Text(
                'Se abre el domingo ${apertura.day} de '
                '${_nombresMeses[apertura.month - 1]}',
              ),
            ),
          ),
        );
      }
    }
    // Sin reserva y la franja aún es futura: Reservar. Si el aforo está
    // completo, el botón sigue activo porque la reserva pasa a lista de espera
    // (Req 8.5); solo se deshabilita mientras se recarga el estado.
    final enEspera = franja.aforoCompleto;
    return Align(
      alignment: Alignment.centerRight,
      child: FilledButton.icon(
        onPressed: () => onReservar(claseId),
        icon: const Icon(Icons.event_available),
        label: Text(enEspera ? 'Apuntarme a la espera' : 'Reservar'),
      ),
    );
  }
}

/// Envoltura expandible de una franja que carga, bajo demanda, la lista de
/// apuntados de la Clase (confirmados y lista de espera).
///
/// La ven todos los Usuarios (RPC `apuntados_clase`, migración 0014). Las
/// acciones de gestión (editar/eliminar la franja) solo se muestran al
/// superadministrador (Req 8.1). El propio Usuario aparece marcado con "(tú)".
class _FranjaExpandible extends ConsumerWidget {
  const _FranjaExpandible({
    required this.clase,
    required this.cabecera,
    required this.esSuperadmin,
    required this.onEditarFranja,
    required this.onEliminarFranja,
  });

  final Clase clase;
  final Widget cabecera;

  /// Si es `true`, se muestran las acciones de gestión de la franja.
  final bool esSuperadmin;

  /// Abre la edición de esta franja (Req 8.1).
  final Future<void> Function(Clase clase) onEditarFranja;

  /// Elimina esta franja con confirmación (Req 8.1).
  final Future<void> Function(Clase clase) onEliminarFranja;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Id del Usuario de la sesión, para marcarlo como "(tú)" en la lista.
    final miId = ref.watch(profileNotifierProvider).asData?.value.id;

    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(top: 8),
      title: cabecera,
      children: [
        // Acciones de gestión de la franja (editar/eliminar), solo visibles
        // para el superadministrador (Req 8.1).
        if (esSuperadmin) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: OverflowBar(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => onEditarFranja(clase),
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Editar franja'),
                ),
                TextButton.icon(
                  onPressed: () => onEliminarFranja(clase),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Eliminar franja'),
                ),
              ],
            ),
          ),
          const Divider(),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Apuntados',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        // Aviso de privacidad: los socios saben que su nombre es visible.
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => PrivacidadScreen.abrir(context),
            icon: const Icon(Icons.info_outline, size: 16),
            label: const Text(
              'Los socios ven el nombre de quien se apunta',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ),
        FutureBuilder<List<Apuntado>>(
          future: ref.read(reservasRepositoryProvider).getApuntados(clase.id),
          builder: (context, snapshot) {
            // En las recargas se sigue mostrando la lista anterior hasta que
            // llega la nueva: la rueda solo sale en la primera carga.
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return const Padding(
                padding: EdgeInsets.all(8),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshot.hasError) {
              return const Padding(
                padding: EdgeInsets.all(8),
                child: Text('No se pudo cargar la lista de apuntados'),
              );
            }
            final apuntados = snapshot.data ?? const <Apuntado>[];
            if (apuntados.isEmpty) {
              return const Padding(
                padding: EdgeInsets.all(8),
                child: Text('Nadie se ha apuntado todavía'),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: apuntados
                  .map((apuntado) {
                    final estado = apuntado.esConfirmado
                        ? 'Plaza confirmada'
                        : 'Lista de espera (posición ${apuntado.posicion})';
                    final soyYo = apuntado.userId == miId;
                    // Solo el superadministrador recibe `esSuelto`: el nombre sale
                    // en naranja (en vez de negro) para que sepa a quién hay
                    // que cobrar la clase.
                    final cobrar = apuntado.esSuelto;
                    const naranja = Colors.orange;
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        apuntado.esConfirmado
                            ? Icons.check_circle_outline
                            : Icons.hourglass_empty,
                      ),
                      title: Text(
                        soyYo
                            ? '${apuntado.nombreCompleto} (tú)'
                            : apuntado.nombreCompleto,
                        style: soyYo || cobrar
                            ? TextStyle(
                                fontWeight: soyYo ? FontWeight.bold : null,
                                color: cobrar ? naranja.shade800 : null,
                              )
                            : null,
                      ),
                      subtitle: Text(estado),
                      trailing: cobrar
                          ? Chip(
                              label: Text(
                                apuntado.esConfirmado
                                    ? 'Cobrar clase'
                                    : 'Cobrar si entra',
                              ),
                              avatar: const Icon(
                                Icons.payments_outlined,
                                size: 16,
                              ),
                              backgroundColor: naranja.withValues(alpha: 0.25),
                              side: const BorderSide(color: naranja),
                              visualDensity: VisualDensity.compact,
                            )
                          : apuntado.bonoAgotado
                          // Última clase del bono: aviso informativo. La clase
                          // ya está pagada, no se cobra.
                          ? Chip(
                              label: const Text('Bono agotado'),
                              avatar: const Icon(
                                Icons.confirmation_number_outlined,
                                size: 16,
                              ),
                              backgroundColor: Colors.blue.withValues(
                                alpha: 0.15,
                              ),
                              side: const BorderSide(color: Colors.blue),
                              visualDensity: VisualDensity.compact,
                            )
                          : null,
                    );
                  })
                  .toList(growable: false),
            );
          },
        ),
      ],
    );
  }
}

/// Menú flotante de gestión del superadministrador (Req 8.1, 8.2).
///
/// Agrupa las acciones de gestión en un `PopupMenuButton` sobre un
/// `FloatingActionButton` para no saturar la pantalla: "Añadir franjas" (por
/// rango) y "Editar plan del día". Solo se renderiza cuando el Usuario actual
/// es superadministrador.
class _MenuGestionAdmin extends StatelessWidget {
  const _MenuGestionAdmin({
    required this.onAnadirFranja,
    required this.onEditarPlan,
  });

  final Future<void> Function() onAnadirFranja;
  final Future<void> Function() onEditarPlan;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Gestionar día',
      onSelected: (opcion) {
        switch (opcion) {
          case 'anadir':
            onAnadirFranja();
          case 'plan':
            onEditarPlan();
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem<String>(
          value: 'anadir',
          child: ListTile(
            leading: Icon(Icons.add),
            title: Text('Añadir clases adicionales'),
          ),
        ),
        PopupMenuItem<String>(
          value: 'plan',
          child: ListTile(
            leading: Icon(Icons.fitness_center),
            title: Text('Editar plan del día'),
          ),
        ),
      ],
      child: const FloatingActionButton(
        onPressed: null,
        child: Icon(Icons.admin_panel_settings),
      ),
    );
  }
}

/// Una clase concreta a crear: hora de inicio y su monitor.
class _FranjaGenerada {
  const _FranjaGenerada({required this.hora, required this.monitor});

  /// Hora de inicio de la clase (admite minutos, p. ej. 9:15).
  final TimeOfDay hora;

  /// Monitor asignado a esta clase concreta.
  final String monitor;
}

/// Datos recogidos por [_RangoFranjasDialog] al crear clases adicionales.
///
/// Un rango de 18:00 a 20:00 produce dos clases (18–19 y 19–20); uno de 9:15 a
/// 10:15, una sola. Cada clase lleva su monitor y comparten el [aforo].
class _DatosFranja {
  const _DatosFranja({required this.aforo, required this.franjas});

  /// Aforo común a todas las clases del rango; invariante 1..10.
  final int aforo;

  /// Clases de una hora generadas a partir del rango, con su monitor.
  final List<_FranjaGenerada> franjas;
}

/// Datos recogidos al editar una franja existente (hora, aforo y monitor).
class _DatosEdicionFranja {
  const _DatosEdicionFranja({
    required this.hora,
    required this.aforo,
    required this.monitor,
  });

  final TimeOfDay hora;
  final int aforo;
  final String monitor;
}

/// Interpreta una hora escrita a mano: "9:15", "09:15", "9.15" o "18".
///
/// Devuelve `null` si no es una hora válida. Si [admite24] es `true`, acepta
/// además "24:00" (fin del día), que se devuelve como 24 h y 0 min.
({int hora, int minuto})? _leerHora(String? texto, {bool admite24 = false}) {
  final limpio = (texto ?? '').trim().replaceAll('.', ':');
  final coincidencia = RegExp(r'^(\d{1,2})(?::(\d{2}))?$').firstMatch(limpio);
  if (coincidencia == null) return null;
  final hora = int.parse(coincidencia.group(1)!);
  final minuto = int.parse(coincidencia.group(2) ?? '0');
  if (minuto > 59) return null;
  if (hora == 24 && minuto == 0 && admite24) return (hora: 24, minuto: 0);
  if (hora > 23) return null;
  return (hora: hora, minuto: minuto);
}

/// Formatea minutos desde medianoche como "HH:mm".
String _formatearMinutos(int minutos) {
  final h = (minutos ~/ 60).toString().padLeft(2, '0');
  final m = (minutos % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

/// Campo de texto para escribir una hora ("9:15", "18:00"...).
class _CampoHora extends StatelessWidget {
  const _CampoHora({
    required this.controller,
    required this.etiqueta,
    this.admite24 = false,
    this.onChanged,
  });

  final TextEditingController controller;
  final String etiqueta;
  final bool admite24;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      keyboardType: TextInputType.datetime,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9:.]')),
        LengthLimitingTextInputFormatter(5),
      ],
      decoration: InputDecoration(
        labelText: etiqueta,
        hintText: 'HH:mm',
        border: const OutlineInputBorder(),
        prefixIcon: const Icon(Icons.access_time),
      ),
      onChanged: onChanged,
      validator: (valor) => _leerHora(valor, admite24: admite24) == null
          ? 'Hora no válida (p. ej. 9:15)'
          : null,
    );
  }
}

/// Selector de monitor entre los de [kMonitores].
///
/// Si [valor] no está en la lista (clases antiguas con otro nombre), se añade
/// como opción para no perderlo al editar.
class _SelectorMonitor extends StatelessWidget {
  const _SelectorMonitor({
    super.key,
    required this.valor,
    required this.onChanged,
    this.etiqueta = 'Monitor',
  });

  final String valor;
  final ValueChanged<String> onChanged;
  final String etiqueta;

  @override
  Widget build(BuildContext context) {
    final opciones = [...kMonitores, if (!kMonitores.contains(valor)) valor];
    return DropdownButtonFormField<String>(
      initialValue: valor,
      decoration: InputDecoration(
        labelText: etiqueta,
        border: const OutlineInputBorder(),
        prefixIcon: const Icon(Icons.person_outline),
      ),
      items: [
        for (final monitor in opciones)
          DropdownMenuItem<String>(value: monitor, child: Text(monitor)),
      ],
      onChanged: (nuevo) {
        if (nuevo != null) onChanged(nuevo);
      },
    );
  }
}

/// Diálogo para crear clases adicionales a partir de un rango de horas.
///
/// Las clases del horario fijo las genera el servidor solo (migración 0021);
/// este diálogo es para las extra. Se escribe la hora de inicio y la de fin
/// (admite minutos, p. ej. 9:15 a 10:15) y se crea una clase de una hora por
/// cada hora completa del rango. Cada clase tiene su selector de monitor
/// (Vidal por defecto) y todas comparten el aforo.
class _RangoFranjasDialog extends StatefulWidget {
  const _RangoFranjasDialog();

  @override
  State<_RangoFranjasDialog> createState() => _RangoFranjasDialogState();
}

class _RangoFranjasDialogState extends State<_RangoFranjasDialog> {
  final _formKey = GlobalKey<FormState>();
  final _desdeController = TextEditingController(text: '18:00');
  final _hastaController = TextEditingController(text: '19:00');
  final _aforoController = TextEditingController(text: '$kAforoMax');

  /// Monitor de cada clase, por minuto de inicio desde medianoche. Se conserva
  /// al cambiar el rango para no perder lo elegido.
  final Map<int, String> _monitores = <int, String>{};

  @override
  void dispose() {
    _desdeController.dispose();
    _hastaController.dispose();
    _aforoController.dispose();
    super.dispose();
  }

  /// Minutos de inicio (desde medianoche) de cada clase del rango, o una
  /// lista vacía si alguna hora no es válida o el rango no da una clase.
  List<int> get _inicios {
    final desde = _leerHora(_desdeController.text);
    final hasta = _leerHora(_hastaController.text, admite24: true);
    if (desde == null || hasta == null) return const [];
    final inicio = desde.hora * 60 + desde.minuto;
    final fin = hasta.hora * 60 + hasta.minuto;
    const duracion = kDuracionFranjaHoras * 60;
    return [for (var m = inicio; m + duracion <= fin; m += duracion) m];
  }

  String _monitorDe(int minuto) => _monitores[minuto] ?? kMonitorPorDefecto;

  void _guardar() {
    if (!_formKey.currentState!.validate()) return;
    final inicios = _inicios;
    if (inicios.isEmpty) return;

    Navigator.of(context).pop(
      _DatosFranja(
        aforo: int.parse(_aforoController.text.trim()),
        franjas: [
          for (final m in inicios)
            _FranjaGenerada(
              hora: TimeOfDay(hour: m ~/ 60, minute: m % 60),
              monitor: _monitorDe(m),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inicios = _inicios;
    final horasEscritas =
        _leerHora(_desdeController.text) != null &&
        _leerHora(_hastaController.text, admite24: true) != null;

    return AlertDialog(
      title: const Text('Añadir clases adicionales'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Las clases del horario habitual se crean solas. Aquí puedes '
                'añadir clases extra de una hora.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _CampoHora(
                      controller: _desdeController,
                      etiqueta: 'Desde',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _CampoHora(
                      controller: _hastaController,
                      etiqueta: 'Hasta',
                      admite24: true,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _aforoController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Aforo ($kAforoMin-$kAforoMax)',
                  border: OutlineInputBorder(),
                ),
                validator: (valor) {
                  final numero = int.tryParse(valor?.trim() ?? '');
                  if (numero == null) return 'Introduce un número';
                  if (numero < kAforoMin || numero > kAforoMax) {
                    return 'El aforo debe estar entre $kAforoMin y $kAforoMax';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              if (horasEscritas && inicios.isEmpty)
                const Text(
                  'El rango debe durar al menos una hora '
                  '(por ejemplo, de 9:15 a 10:15).',
                  style: TextStyle(color: Colors.red),
                )
              else if (inicios.isNotEmpty) ...[
                Text(
                  inicios.length == 1
                      ? 'Se creará 1 clase:'
                      : 'Se crearán ${inicios.length} clases:',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                for (final m in inicios) ...[
                  _SelectorMonitor(
                    key: ValueKey(m),
                    etiqueta:
                        '${_formatearMinutos(m)} - '
                        '${_formatearMinutos(m + kDuracionFranjaHoras * 60)}',
                    valor: _monitorDe(m),
                    onChanged: (monitor) =>
                        setState(() => _monitores[m] = monitor),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: inicios.isEmpty ? null : _guardar,
          child: const Text('Crear'),
        ),
      ],
    );
  }
}

/// Diálogo de edición de una clase existente: hora, aforo y monitor.
class _EditarFranjaDialog extends StatefulWidget {
  const _EditarFranjaDialog({required this.claseInicial});

  final Clase claseInicial;

  @override
  State<_EditarFranjaDialog> createState() => _EditarFranjaDialogState();
}

class _EditarFranjaDialogState extends State<_EditarFranjaDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _horaController;
  late final TextEditingController _aforoController;
  late String _monitor;

  @override
  void initState() {
    super.initState();
    final clase = widget.claseInicial;
    _horaController = TextEditingController(
      text: _formatearMinutos(clase.horario.hour * 60 + clase.horario.minute),
    );
    _aforoController = TextEditingController(text: clase.aforo.toString());
    _monitor = clase.monitor;
  }

  @override
  void dispose() {
    _horaController.dispose();
    _aforoController.dispose();
    super.dispose();
  }

  void _guardar() {
    if (!_formKey.currentState!.validate()) return;
    final hora = _leerHora(_horaController.text)!;
    Navigator.of(context).pop(
      _DatosEdicionFranja(
        hora: TimeOfDay(hour: hora.hora, minute: hora.minuto),
        aforo: int.parse(_aforoController.text.trim()),
        monitor: _monitor,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Editar clase'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _CampoHora(controller: _horaController, etiqueta: 'Hora de inicio'),
            const SizedBox(height: 12),
            TextFormField(
              controller: _aforoController,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Aforo ($kAforoMin-$kAforoMax)',
                border: OutlineInputBorder(),
              ),
              validator: (valor) {
                final numero = int.tryParse(valor?.trim() ?? '');
                if (numero == null) return 'Introduce un número';
                if (numero < kAforoMin || numero > kAforoMax) {
                  return 'El aforo debe estar entre $kAforoMin y $kAforoMax';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            _SelectorMonitor(
              valor: _monitor,
              onChanged: (monitor) => setState(() => _monitor = monitor),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _guardar, child: const Text('Guardar')),
      ],
    );
  }
}

/// Diálogo de edición del plan de entrenamiento del día (Req 8.1, 8.2).
///
/// Edita la lista de actividades mediante un `TextField` multilínea con una
/// actividad por línea; al guardar se convierte en `List<String>` descartando
/// las líneas vacías. Se prellena con el plan actual si existe.
class _PlanDialog extends StatefulWidget {
  const _PlanDialog({this.actividades});

  final List<String>? actividades;

  @override
  State<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends State<_PlanDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: (widget.actividades ?? const <String>[]).join('\n'),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Convierte el texto en una lista de actividades (una por línea, sin vacías)
  /// y la devuelve al cerrar el diálogo.
  void _guardar() {
    final actividades = _controller.text
        .split('\n')
        .map((linea) => linea.trim())
        .where((linea) => linea.isNotEmpty)
        .toList(growable: false);
    Navigator.of(context).pop(actividades);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Editar plan del día'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Una actividad por línea:'),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            maxLines: 8,
            minLines: 4,
            decoration: const InputDecoration(
              hintText: 'Calentamiento\nFuerza\nCardio',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _guardar, child: const Text('Guardar')),
      ],
    );
  }
}

/// Vista de error del día con opción de reintentar.
class _ErrorDia extends StatelessWidget {
  const _ErrorDia({required this.mensaje, required this.onReintentar});

  final String mensaje;
  final VoidCallback onReintentar;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 16),
            Text(mensaje, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onReintentar,
              child: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }
}
