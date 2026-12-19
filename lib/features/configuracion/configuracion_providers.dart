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

/// Duración de la caducidad del bono: [meses] y [dias] que se suman.
class CaducidadBono {
  /// Crea la duración con sus meses y días.
  const CaducidadBono(this.meses, this.dias);

  /// Meses de validez.
  final int meses;

  /// Días de validez que se suman a los meses.
  final int dias;

  /// Texto legible: "1 mes y 7 días", "2 meses", "10 días".
  String get texto {
    final partes = <String>[
      if (meses > 0) meses == 1 ? '1 mes' : '$meses meses',
      if (dias > 0) dias == 1 ? '1 día' : '$dias días',
    ];
    return partes.join(' y ');
  }
}

/// Lee la duración de la caducidad del bono del servidor (migración 0027).
///
/// Si no se puede leer devuelve la duración por defecto (1 mes y 7 días).
final caducidadBonoProvider = FutureProvider<CaducidadBono>((ref) async {
  const porDefecto = CaducidadBono(
    kCaducidadBonoMesesPorDefecto,
    kCaducidadBonoDiasPorDefecto,
  );
  try {
    final row = await Supabase.instance.client
        .from('configuracion')
        .select('bono_caducidad_meses, bono_caducidad_dias')
        .eq('id', true)
        .maybeSingle();
    if (row == null) return porDefecto;
    return CaducidadBono(
      (row['bono_caducidad_meses'] as num?)?.toInt() ??
          kCaducidadBonoMesesPorDefecto,
      (row['bono_caducidad_dias'] as num?)?.toInt() ??
          kCaducidadBonoDiasPorDefecto,
    );
  } on Object {
    return porDefecto;
  }
});

/// Guarda la nueva duración de la caducidad del bono (solo superadministrador)
/// y refresca [caducidadBonoProvider]. Solo afecta a los bonos que se activen
/// a partir de ahora.
Future<void> guardarCaducidadBono(
  WidgetRef ref, {
  required int meses,
  required int dias,
}) async {
  try {
    await Supabase.instance.client.rpc(
      'actualizar_caducidad_bono',
      params: {'p_meses': meses, 'p_dias': dias},
    );
  } on PostgrestException catch (e) {
    if (e.code == '42501') throw const AutorizacionInsuficienteFailure();
    throw OperacionFallidaFailure(
      e.message.trim().isEmpty
          ? 'No se ha podido guardar la caducidad'
          : e.message.trim(),
    );
  }
  ref.invalidate(caducidadBonoProvider);
}

/// Formatea la fecha de caducidad del bono como "dd/MM/yyyy".
String formatearFechaCaducidad(DateTime fecha) {
  final d = fecha.day.toString().padLeft(2, '0');
  final m = fecha.month.toString().padLeft(2, '0');
  return '$d/$m/${fecha.year}';
}

/// Último día en el que se puede reservar ahora mismo (migración 0032).
///
/// Las reservas se abren por bloques de 2 semanas, cada uno el domingo anterior
/// a las 23:59. Devuelve `null` si no se puede leer; entonces la app no bloquea
/// nada y decide el servidor al reservar.
final reservasAbiertasHastaProvider = FutureProvider<DateTime?>((ref) async {
  try {
    final fecha = await Supabase.instance.client.rpc('reservas_abiertas_hasta');
    return DateTime.tryParse('$fecha');
  } on Object {
    return null;
  }
});

/// Hora a la que se abre cada bloque de reservas, como "10:00" (migración
/// 0033). `null` si no se puede leer; entonces el aviso no indica la hora.
final reservasHoraAperturaProvider = FutureProvider<String?>((ref) async {
  try {
    final hora = await Supabase.instance.client.rpc('reservas_hora_apertura');
    final texto = '$hora';
    // El servidor devuelve "10:00:00"; se muestra "10:00".
    return texto.length >= 5 ? texto.substring(0, 5) : null;
  } on Object {
    return null;
  }
});

/// Texto legible de una antelación: "2 h", "1 h 15 min", "45 min".
String formatearAntelacion(int minutos) {
  final h = minutos ~/ 60;
  final m = minutos % 60;
  if (h == 0) return '$m min';
  if (m == 0) return '$h h';
  return '$h h $m min';
}
