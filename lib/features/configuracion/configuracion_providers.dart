// Configuración global del gimnasio editable por el administrador.
//
// Hoy solo incluye la antelación mínima (en minutos) con la que se puede
// cancelar una reserva y recuperar la clase del bono (migración 0022, tabla
// `configuracion`). Cualquier usuario autenticado puede leerla; solo el
// superadministrador la cambia, mediante la RPC `actualizar_cancelacion_minutos`.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/constants.dart';
import '../../core/error/failures.dart';

/// Lee la antelación de cancelación del servidor, en minutos.
///
/// Si no se puede leer (sin red, migración sin aplicar) devuelve el valor por
/// defecto de 2 horas, que es el comportamiento anterior.
final cancelacionMinutosProvider = FutureProvider<int>((ref) async {
  try {
    final row = await Supabase.instance.client
        .from('configuracion')
        .select('cancelacion_minutos')
        .eq('id', true)
        .maybeSingle();
    final minutos = (row?['cancelacion_minutos'] as num?)?.toInt();
    return minutos ?? kCancelacionMinutosPorDefecto;
  } on Object {
    return kCancelacionMinutosPorDefecto;
  }
});

/// Guarda la nueva antelación de cancelación (solo superadministrador) y
/// refresca [cancelacionMinutosProvider].
///
/// Lanza [OperacionFallidaFailure] o [AutorizacionInsuficienteFailure] si el
/// servidor rechaza el valor.
Future<void> guardarCancelacionMinutos(WidgetRef ref, int minutos) async {
  try {
    await Supabase.instance.client.rpc(
      'actualizar_cancelacion_minutos',
      params: {'p_minutos': minutos},
    );
  } on PostgrestException catch (e) {
    if (e.code == '42501') throw const AutorizacionInsuficienteFailure();
    throw OperacionFallidaFailure(
      e.message.trim().isEmpty
          ? 'No se ha podido guardar la antelación'
          : e.message.trim(),
    );
  }
  ref.invalidate(cancelacionMinutosProvider);
}

/// Texto legible de una antelación: "2 h", "1 h 15 min", "45 min".
String formatearAntelacion(int minutos) {
  final h = minutos ~/ 60;
  final m = minutos % 60;
  if (h == 0) return '$m min';
  if (m == 0) return '$h h';
  return '$h h $m min';
}
