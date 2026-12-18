// Pantalla del panel de administración (Servicio_Administracion).
//
// Solo accesible para un Superadministrador (la pestaña que la contiene únicamente
// se muestra si el Usuario actual tiene rol de superadministrador, Req 5.3; la
// autorización crítica la refuerza además el backend vía RLS/RPC, Req 5.4).
//
// Funciones:
//   - Listado de Usuarios (Req 6.1): por cada Usuario muestra nombre y
//     apellidos, correo electrónico, Estado_Usuario (activo/suspendido con
//     color), Saldo_De_Clases y si es superadministrador.
//   - Acciones por Usuario mediante un menú:
//       * suspender / reactivar según su estado (Req 6.2, 6.3),
//       * eliminar con diálogo de confirmación (Req 6.4, 6.7),
//       * restablecer bono a 10 (Req 6.5),
//       * ajustar bono con un campo numérico 0..10 (Req 6.6),
//       * conceder superadministrador (Req 5.1, 5.2).
//   - Buscador por nombre, apellidos o correo (sin distinguir tildes) y
//     filtros rápidos (todos / sin clases / suspendidos).
//   - Botón "Activar bono" visible en cada Usuario, con confirmación, que
//     carga el bono completo (10 clases) sin pasar por el menú.
//
// Los `Failure` de dominio se muestran como notificaciones rojas en español
// (p. ej. MaxSuperadminsFailure o AutoeliminacionFailure); nunca se muestran trazas
// técnicas. Los estados de carga y error del listado se reflejan con un
// indicador de progreso y una vista de error con reintento.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/error/failures.dart';
import '../../../../core/config/constants.dart';
import '../../../../shared/widgets/widgets.dart';
import '../../../configuracion/configuracion_providers.dart';
import '../../../profile/domain/entities/profile.dart';
import '../../domain/usuarios_filtro.dart';
import '../providers/admin_providers.dart';

/// Pantalla de gestión de Usuarios para superadministradores.
class AdminScreen extends ConsumerStatefulWidget {
  /// Crea la pantalla del panel de administración.
  const AdminScreen({super.key});

  @override
  ConsumerState<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends ConsumerState<AdminScreen> {
  /// Texto del buscador.
  final _busquedaController = TextEditingController();

  /// Filtro rápido seleccionado.
  FiltroUsuarios _filtro = FiltroUsuarios.todos;

  @override
  void dispose() {
    _busquedaController.dispose();
    super.dispose();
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

  /// Traduce un error a un mensaje legible en español (Req 5.2, 6.7, etc.).
  String _mensajeDeError(Object error) {
    if (error is Failure) return error.mensaje;
    return 'Ha ocurrido un error. Inténtalo de nuevo.';
  }

  /// Ejecuta una acción administrativa capturando los `Failure` de dominio para
  /// mostrarlos como notificación de error; en caso de éxito muestra
  /// [mensajeExito] en verde.
  Future<void> _ejecutarAccion(
    Future<void> Function() accion, {
    required String mensajeExito,
  }) async {
    try {
      await accion();
      _mostrarExito(mensajeExito);
    } on Failure catch (failure) {
      _mostrarError(failure.mensaje);
    } on Object catch (error) {
      _mostrarError(_mensajeDeError(error));
    }
  }

  /// Suspende a un Usuario (Req 6.2).
  Future<void> _suspender(Profile usuario) => _ejecutarAccion(
    () => ref.read(adminNotifierProvider.notifier).suspend(usuario.id),
    mensajeExito: 'Usuario suspendido',
  );

  /// Reactiva a un Usuario (Req 6.3).
  Future<void> _reactivar(Profile usuario) => _ejecutarAccion(
    () => ref.read(adminNotifierProvider.notifier).reactivate(usuario.id),
    mensajeExito: 'Usuario reactivado',
  );

  /// Restablece el bono de un Usuario a 10 (Req 6.5).
  Future<void> _restablecerBono(Profile usuario) => _ejecutarAccion(
    () => ref.read(adminNotifierProvider.notifier).restablecerBono(usuario.id),
    mensajeExito: 'Bono restablecido a 10 clases',
  );

  /// Activa el bono completo (10 clases) tras confirmar. Es el atajo del botón
  /// visible de cada Usuario; usa la misma RPC que "Restablecer bono".
  Future<void> _activarBono(Profile usuario) async {
    final proximas =
        ref
            .read(sueltasPorUsuarioProvider)
            .asData
            ?.value[usuario.id]
            ?.proximas ??
        0;
    final aviso = proximas == 0
        ? ''
        : '\n\nTiene $proximas clases sueltas próximas: se pagarán con el '
              'bono y se descontarán del saldo (hasta donde llegue).';
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Activar bono'),
        content: Text(
          '¿Cargar 10 clases a ${usuario.nombre} ${usuario.apellidos}?\n\n'
          'Saldo actual: ${usuario.saldoClases}. '
          'El saldo pasará a 10 (no se suman).$aviso',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Activar'),
          ),
        ],
      ),
    );

    if (confirmado != true) return;

    await _ejecutarAccion(
      () =>
          ref.read(adminNotifierProvider.notifier).restablecerBono(usuario.id),
      mensajeExito: 'Bono activado: ${usuario.nombre} tiene ahora 10 clases',
    );
  }

  /// Cambia al Usuario entre cliente con bono y cliente por clase suelta.
  Future<void> _cambiarTipoCliente(Profile usuario) {
    final nuevo = usuario.esSuelto ? TipoCliente.bono : TipoCliente.suelto;
    return _ejecutarAccion(
      () => ref
          .read(adminNotifierProvider.notifier)
          .establecerTipoCliente(usuario.id, nuevo),
      mensajeExito: nuevo == TipoCliente.suelto
          ? '${usuario.nombre} ahora paga por clase suelta'
          : '${usuario.nombre} ahora usa bono',
    );
  }

  /// Abre el diálogo para fijar con cuánta antelación se puede cancelar y
  /// recuperar la clase del bono, y lo guarda.
  Future<void> _configurarCancelacion() async {
    final actual =
        ref.read(cancelacionMinutosProvider).asData?.value ??
        kCancelacionMinutosPorDefecto;
    final minutos = await showDialog<int>(
      context: context,
      builder: (_) => _CancelacionDialog(minutosIniciales: actual),
    );
    if (minutos == null) return;

    await _ejecutarAccion(
      () => guardarCancelacionMinutos(ref, minutos),
      mensajeExito:
          'Penalización: se pierde la clase si se cancela con menos de '
          '${formatearAntelacion(minutos)}',
    );
  }

  /// Abre el diálogo para fijar la duración de la caducidad del bono y la
  /// guarda. Solo afecta a los bonos que se activen a partir de ahora.
  Future<void> _configurarCaducidad() async {
    final actual =
        ref.read(caducidadBonoProvider).asData?.value ??
        const CaducidadBono(
          kCaducidadBonoMesesPorDefecto,
          kCaducidadBonoDiasPorDefecto,
        );
    final nueva = await showDialog<CaducidadBono>(
      context: context,
      builder: (_) => _CaducidadDialog(inicial: actual),
    );
    if (nueva == null) return;

    await _ejecutarAccion(
      () => guardarCaducidadBono(ref, meses: nueva.meses, dias: nueva.dias),
      mensajeExito:
          'Los bonos que se activen a partir de ahora caducan a los '
          '${nueva.texto}',
    );
  }

  /// Concede el rol de superadministrador a un Usuario (Req 5.1, 5.2).
  Future<void> _concederSuperadmin(Profile usuario) => _ejecutarAccion(
    () => ref.read(adminNotifierProvider.notifier).grantSuperadmin(usuario.id),
    mensajeExito: 'Rol de superadministrador concedido',
  );

  /// Elimina a un Usuario tras confirmación (Req 6.4, 6.7).
  Future<void> _eliminar(Profile usuario) async {
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar usuario'),
        content: Text(
          '¿Seguro que quieres eliminar a ${usuario.nombre} '
          '${usuario.apellidos}? Esta acción no se puede deshacer.',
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

    if (confirmado != true) return;

    await _ejecutarAccion(
      () => ref.read(adminNotifierProvider.notifier).delete(usuario.id),
      mensajeExito: 'Usuario eliminado',
    );
  }

  /// Ajusta el bono de un Usuario mediante un diálogo con un campo numérico
  /// (0..10) (Req 6.6).
  Future<void> _ajustarBono(Profile usuario) async {
    final valor = await showDialog<int>(
      context: context,
      builder: (context) =>
          _AjustarBonoDialog(valorInicial: usuario.saldoClases),
    );

    if (valor == null) return;

    await _ejecutarAccion(
      () => ref
          .read(adminNotifierProvider.notifier)
          .ajustarBono(usuario.id, valor),
      mensajeExito: 'Bono ajustado a $valor clases',
    );
  }

  @override
  Widget build(BuildContext context) {
    final estadoUsuarios = ref.watch(adminNotifierProvider);
    final sueltas =
        ref.watch(sueltasPorUsuarioProvider).asData?.value ??
        const <String, ClasesSueltas>{};

    return Scaffold(
      appBar: AppBar(
        title: const Text('Administración'),
        actions: [
          IconButton(
            tooltip: 'Antelación para cancelar',
            icon: const Icon(Icons.timer_outlined),
            onPressed: _configurarCancelacion,
          ),
          IconButton(
            tooltip: 'Caducidad del bono',
            icon: const Icon(Icons.event_busy_outlined),
            onPressed: _configurarCaducidad,
          ),
        ],
      ),
      body: estadoUsuarios.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _ErrorAdmin(
          mensaje: _mensajeDeError(error),
          onReintentar: () =>
              ref.read(adminNotifierProvider.notifier).refresh(),
        ),
        data: (usuarios) {
          if (usuarios.isEmpty) {
            return const Center(child: Text('No hay usuarios registrados'));
          }
          final filtrados = filtrarUsuarios(
            usuarios,
            busqueda: _busquedaController.text,
            filtro: _filtro,
          );
          return Column(
            children: [
              _BarraBusqueda(
                controller: _busquedaController,
                filtro: _filtro,
                totalUsuarios: usuarios.length,
                totalFiltrados: filtrados.length,
                onBusquedaCambiada: () => setState(() {}),
                onFiltroCambiado: (filtro) => setState(() => _filtro = filtro),
              ),
              const Divider(height: 1),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () =>
                      ref.read(adminNotifierProvider.notifier).refresh(),
                  child: filtrados.isEmpty
                      // ListView para que el gesto de refrescar siga funcionando.
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            Padding(
                              padding: EdgeInsets.all(32),
                              child: Text(
                                'Ningún usuario coincide con la búsqueda',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: filtrados.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final usuario = filtrados[index];
                            return _UsuarioTile(
                              usuario: usuario,
                              sueltas: sueltas[usuario.id],
                              onActivarBono: () => _activarBono(usuario),
                              onSuspender: () => _suspender(usuario),
                              onReactivar: () => _reactivar(usuario),
                              onEliminar: () => _eliminar(usuario),
                              onRestablecerBono: () =>
                                  _restablecerBono(usuario),
                              onAjustarBono: () => _ajustarBono(usuario),
                              onCambiarTipoCliente: () =>
                                  _cambiarTipoCliente(usuario),
                              onConcederSuperadmin: () =>
                                  _concederSuperadmin(usuario),
                            );
                          },
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Acciones administrativas disponibles en el menú de cada Usuario.
enum _AccionUsuario {
  suspender,
  reactivar,
  eliminar,
  restablecerBono,
  ajustarBono,
  cambiarTipoCliente,
  concederSuperadmin,
}

/// Fila que resume un Usuario y ofrece el menú de acciones (Req 6.1).
class _UsuarioTile extends StatelessWidget {
  const _UsuarioTile({
    required this.usuario,
    required this.sueltas,
    required this.onActivarBono,
    required this.onSuspender,
    required this.onReactivar,
    required this.onEliminar,
    required this.onRestablecerBono,
    required this.onAjustarBono,
    required this.onCambiarTipoCliente,
    required this.onConcederSuperadmin,
  });

  final Profile usuario;

  /// Clases sueltas del Usuario; `null` si no tiene ninguna.
  final ClasesSueltas? sueltas;
  final VoidCallback onActivarBono;
  final VoidCallback onSuspender;
  final VoidCallback onReactivar;
  final VoidCallback onEliminar;
  final VoidCallback onRestablecerBono;
  final VoidCallback onAjustarBono;
  final VoidCallback onCambiarTipoCliente;
  final VoidCallback onConcederSuperadmin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ListTile(
      isThreeLine: true,
      leading: CircleAvatar(
        backgroundImage:
            (usuario.fotoUrl != null && usuario.fotoUrl!.isNotEmpty)
            ? NetworkImage(usuario.fotoUrl!)
            : null,
        child: (usuario.fotoUrl == null || usuario.fotoUrl!.isEmpty)
            ? const Icon(Icons.person)
            : null,
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              '${usuario.nombre} ${usuario.apellidos}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (usuario.esSuperadmin) ...[
            const SizedBox(width: 8),
            Tooltip(
              message: 'Superadministrador',
              child: Icon(
                Icons.shield,
                size: 18,
                color: theme.colorScheme.primary,
              ),
            ),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(usuario.email, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _EstadoChip(estado: usuario.estado),
              if (usuario.esSuelto)
                const _SueltoChip()
              else if (usuario.bonoCaducado)
                _CaducadoChip(fecha: usuario.bonoCaducaEl!)
              else
                Text('Saldo: ${usuario.saldoClases}'),
              if (!usuario.esSuelto &&
                  !usuario.bonoCaducado &&
                  usuario.bonoCaducaEl != null)
                Text(
                  'Caduca el ${formatearFechaCaducidad(usuario.bonoCaducaEl!)}',
                ),
            ],
          ),
          if (sueltas != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Clases sueltas: ${sueltas!.proximas} próximas, '
                '${sueltas!.total} en total',
                style: const TextStyle(color: Colors.orange),
              ),
            ),
          // Atajo para el caso más habitual: el socio paga y se le carga el
          // bono (y deja de ser cliente por clase). Se oculta si ya lo tiene
          // completo.
          if (usuario.esSuelto ||
              usuario.bonoCaducado ||
              usuario.saldoClases < 10)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton.tonalIcon(
                onPressed: onActivarBono,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.confirmation_number_outlined, size: 18),
                label: const Text('Activar bono (10)'),
              ),
            ),
        ],
      ),
      trailing: PopupMenuButton<_AccionUsuario>(
        tooltip: 'Acciones',
        onSelected: (accion) {
          switch (accion) {
            case _AccionUsuario.suspender:
              onSuspender();
            case _AccionUsuario.reactivar:
              onReactivar();
            case _AccionUsuario.eliminar:
              onEliminar();
            case _AccionUsuario.restablecerBono:
              onRestablecerBono();
            case _AccionUsuario.ajustarBono:
              onAjustarBono();
            case _AccionUsuario.cambiarTipoCliente:
              onCambiarTipoCliente();
            case _AccionUsuario.concederSuperadmin:
              onConcederSuperadmin();
          }
        },
        itemBuilder: (context) => [
          // Suspender / reactivar según el estado actual (Req 6.2, 6.3).
          if (usuario.estaActivo)
            const PopupMenuItem(
              value: _AccionUsuario.suspender,
              child: ListTile(
                leading: Icon(Icons.block),
                title: Text('Suspender'),
              ),
            )
          else
            const PopupMenuItem(
              value: _AccionUsuario.reactivar,
              child: ListTile(
                leading: Icon(Icons.check_circle_outline),
                title: Text('Reactivar'),
              ),
            ),
          const PopupMenuItem(
            value: _AccionUsuario.restablecerBono,
            child: ListTile(
              leading: Icon(Icons.restart_alt),
              title: Text('Restablecer bono'),
            ),
          ),
          const PopupMenuItem(
            value: _AccionUsuario.ajustarBono,
            child: ListTile(
              leading: Icon(Icons.tune),
              title: Text('Ajustar bono'),
            ),
          ),
          PopupMenuItem(
            value: _AccionUsuario.cambiarTipoCliente,
            child: ListTile(
              leading: Icon(
                usuario.esSuelto
                    ? Icons.confirmation_number_outlined
                    : Icons.payments_outlined,
              ),
              title: Text(
                usuario.esSuelto ? 'Cambiar a bono' : 'Cambiar a clase suelta',
              ),
            ),
          ),
          // Conceder superadministrador solo si aún no lo es (Req 5.1, 5.2).
          if (!usuario.esSuperadmin)
            const PopupMenuItem(
              value: _AccionUsuario.concederSuperadmin,
              child: ListTile(
                leading: Icon(Icons.shield_outlined),
                title: Text('Conceder superadmin'),
              ),
            ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _AccionUsuario.eliminar,
            child: ListTile(
              leading: Icon(Icons.delete_outline),
              title: Text('Eliminar'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Buscador y filtros rápidos sobre el listado de Usuarios.
class _BarraBusqueda extends StatelessWidget {
  const _BarraBusqueda({
    required this.controller,
    required this.filtro,
    required this.totalUsuarios,
    required this.totalFiltrados,
    required this.onBusquedaCambiada,
    required this.onFiltroCambiado,
  });

  final TextEditingController controller;
  final FiltroUsuarios filtro;
  final int totalUsuarios;
  final int totalFiltrados;
  final VoidCallback onBusquedaCambiada;
  final ValueChanged<FiltroUsuarios> onFiltroCambiado;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: controller,
            textInputAction: TextInputAction.search,
            onChanged: (_) => onBusquedaCambiada(),
            decoration: InputDecoration(
              hintText: 'Buscar por nombre, apellidos o correo',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: controller.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Borrar búsqueda',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        controller.clear();
                        onBusquedaCambiada();
                      },
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final opcion in FiltroUsuarios.values)
                ChoiceChip(
                  label: Text(opcion.etiqueta),
                  selected: filtro == opcion,
                  onSelected: (_) => onFiltroCambiado(opcion),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            totalFiltrados == totalUsuarios
                ? '$totalUsuarios usuarios'
                : '$totalFiltrados de $totalUsuarios usuarios',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Chip que representa el Estado_Usuario con color (Req 6.1).
class _EstadoChip extends StatelessWidget {
  const _EstadoChip({required this.estado});

  final EstadoUsuario estado;

  @override
  Widget build(BuildContext context) {
    final activo = estado == EstadoUsuario.activo;
    final color = activo ? Colors.green : Colors.red;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Text(
        activo ? 'Activo' : 'Suspendido',
        style: TextStyle(color: color, fontSize: 12),
      ),
    );
  }
}

/// Diálogo para ajustar el bono de un Usuario con un campo numérico 0..10
/// (Req 6.6). Devuelve el valor confirmado o `null` si se cancela.
class _AjustarBonoDialog extends StatefulWidget {
  const _AjustarBonoDialog({required this.valorInicial});

  final int valorInicial;

  @override
  State<_AjustarBonoDialog> createState() => _AjustarBonoDialogState();
}

class _AjustarBonoDialogState extends State<_AjustarBonoDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.valorInicial}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Valida el campo y confirma el nuevo valor del bono (Req 6.6).
  void _confirmar() {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    Navigator.of(context).pop(int.parse(_controller.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ajustar bono'),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Saldo de clases (0 a 10)',
            border: OutlineInputBorder(),
          ),
          validator: (valor) {
            final texto = valor?.trim() ?? '';
            final numero = int.tryParse(texto);
            if (numero == null) {
              return 'Introduce un número válido';
            }
            if (numero < 0 || numero > 10) {
              return 'El valor debe estar entre 0 y 10';
            }
            return null;
          },
          onFieldSubmitted: (_) => _confirmar(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _confirmar, child: const Text('Guardar')),
      ],
    );
  }
}

/// Vista de error con opción de reintentar la carga del listado de Usuarios.
class _ErrorAdmin extends StatelessWidget {
  const _ErrorAdmin({required this.mensaje, required this.onReintentar});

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

/// Chip que marca a un Usuario que paga por clase suelta, para que el
/// administrador sepa que hay que cobrarle la clase.
class _SueltoChip extends StatelessWidget {
  const _SueltoChip();

  @override
  Widget build(BuildContext context) {
    const color = Colors.orange;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: const Text(
        'Por clase (cobrar)',
        style: TextStyle(color: color, fontSize: 12),
      ),
    );
  }
}

/// Chip rojo que marca a un Usuario cuyo bono ha caducado: sus reservas se
/// cobran aparte hasta que se le active un bono nuevo.
class _CaducadoChip extends StatelessWidget {
  const _CaducadoChip({required this.fecha});

  final DateTime fecha;

  @override
  Widget build(BuildContext context) {
    const color = Colors.red;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Text(
        'Bono caducado ${formatearFechaCaducidad(fecha)}',
        style: const TextStyle(color: color, fontSize: 12),
      ),
    );
  }
}

/// Diálogo para fijar la antelación mínima de cancelación en horas y minutos
/// (de [kCancelacionMinutosMin] minutos a 24 h). Devuelve el total en minutos o
/// `null` si se cancela.
class _CancelacionDialog extends StatefulWidget {
  const _CancelacionDialog({required this.minutosIniciales});

  final int minutosIniciales;

  @override
  State<_CancelacionDialog> createState() => _CancelacionDialogState();
}

class _CancelacionDialogState extends State<_CancelacionDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _horas;
  late final TextEditingController _minutos;

  @override
  void initState() {
    super.initState();
    _horas = TextEditingController(text: '${widget.minutosIniciales ~/ 60}');
    _minutos = TextEditingController(text: '${widget.minutosIniciales % 60}');
  }

  @override
  void dispose() {
    _horas.dispose();
    _minutos.dispose();
    super.dispose();
  }

  /// Total de minutos escritos; los campos vacíos cuentan como 0.
  int get _total {
    final h = int.tryParse(_horas.text.trim()) ?? 0;
    final m = int.tryParse(_minutos.text.trim()) ?? 0;
    return h * 60 + m;
  }

  String? _validarTotal(String? _) {
    final m = int.tryParse(_minutos.text.trim()) ?? 0;
    if (m > 59) return 'Los minutos van de 0 a 59';
    if (_total < kCancelacionMinutosMin) {
      return 'Mínimo $kCancelacionMinutosMin minutos';
    }
    if (_total > kCancelacionMinutosMax) return 'Máximo 24 horas';
    return null;
  }

  void _confirmar() {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    Navigator.of(context).pop(_total);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Antelación para cancelar'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Si un socio cancela con menos antelación que esta, pierde la '
              'clase del bono. Entre 5 minutos y 24 horas.',
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _horas,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(2),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Horas',
                      border: OutlineInputBorder(),
                    ),
                    validator: _validarTotal,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _minutos,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(2),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Minutos',
                      border: OutlineInputBorder(),
                    ),
                    onFieldSubmitted: (_) => _confirmar(),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _confirmar, child: const Text('Guardar')),
      ],
    );
  }
}

/// Diálogo para fijar cuánto dura un bono desde que se activa, en meses y
/// días. Devuelve la duración o `null` si se cancela.
class _CaducidadDialog extends StatefulWidget {
  const _CaducidadDialog({required this.inicial});

  final CaducidadBono inicial;

  @override
  State<_CaducidadDialog> createState() => _CaducidadDialogState();
}

class _CaducidadDialogState extends State<_CaducidadDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _meses;
  late final TextEditingController _dias;

  @override
  void initState() {
    super.initState();
    _meses = TextEditingController(text: '${widget.inicial.meses}');
    _dias = TextEditingController(text: '${widget.inicial.dias}');
  }

  @override
  void dispose() {
    _meses.dispose();
    _dias.dispose();
    super.dispose();
  }

  int get _mesesValor => int.tryParse(_meses.text.trim()) ?? 0;
  int get _diasValor => int.tryParse(_dias.text.trim()) ?? 0;

  String? _validar(String? _) {
    if (_mesesValor > kCaducidadBonoMesesMax) {
      return 'Máximo $kCaducidadBonoMesesMax meses';
    }
    if (_diasValor > kCaducidadBonoDiasMax) {
      return 'Máximo $kCaducidadBonoDiasMax días';
    }
    if (_mesesValor + _diasValor == 0) return 'Indica al menos 1 día';
    return null;
  }

  void _confirmar() {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    Navigator.of(context).pop(CaducidadBono(_mesesValor, _diasValor));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Caducidad del bono'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tiempo que dura un bono desde que se activa. Pasado ese '
              'tiempo, las clases que queden no se pueden usar y cada reserva '
              'se cobra aparte. Solo afecta a los bonos que se activen a '
              'partir de ahora.',
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _meses,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(2),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Meses',
                      border: OutlineInputBorder(),
                    ),
                    validator: _validar,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _dias,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Días',
                      border: OutlineInputBorder(),
                    ),
                    onFieldSubmitted: (_) => _confirmar(),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _confirmar, child: const Text('Guardar')),
      ],
    );
  }
}
