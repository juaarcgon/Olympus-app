// Ocupación de un día del calendario (semáforo).
//
// Resume, para cada día, cuánto hueco queda en el conjunto de sus clases.
// Procede de la RPC `ocupacion_rango` (migración 0022), que solo devuelve
// conteos, nunca identidades. Lógica pura y sin dependencias del SDK.

/// Estado de ocupación de un día (colores del semáforo del calendario).
enum EstadoOcupacionDia {
  /// Ninguna plaza ocupada en ninguna clase del día (verde).
  libre,

  /// Algunas plazas ocupadas pero aún queda hueco (amarillo).
  parcial,

  /// Todas las plazas de todas las clases del día ocupadas (rojo).
  completo,
}

/// Ocupación de una clase concreta (sin identidades).
class OcupacionHorario {
  const OcupacionHorario({
    required this.horario,
    required this.aforo,
    required this.confirmadas,
  });

  /// Instante de inicio de la clase.
  final DateTime horario;

  /// Plazas totales de la clase.
  final int aforo;

  /// Plazas confirmadas (ocupadas).
  final int confirmadas;
}

/// Agrupa [clases] por día y calcula el [EstadoOcupacionDia] de cada uno.
///
/// - Solo cuentan las clases que aún no han empezado respecto a [ahora]: lo que
///   ya pasó no sirve para saber si "hay hueco". Un día sin clases futuras no
///   aparece en el resultado (no lleva punto).
/// - [diaDe] convierte el horario de una clase al día del gimnasio (hora de
///   España). La clave del mapa es ese día como `DateTime.utc(año, mes, día)`,
///   que es el formato que usa `table_calendar`.
/// - Estado del día: sin ninguna plaza ocupada es [EstadoOcupacionDia.libre];
///   con todas las plazas ocupadas es [EstadoOcupacionDia.completo]; en
///   cualquier otro caso es [EstadoOcupacionDia.parcial].
Map<DateTime, EstadoOcupacionDia> agruparOcupacionPorDia(
  Iterable<OcupacionHorario> clases, {
  required DateTime ahora,
  required ({int anio, int mes, int dia}) Function(DateTime horario) diaDe,
}) {
  final plazas = <DateTime, int>{};
  final ocupadas = <DateTime, int>{};

  for (final clase in clases) {
    if (!clase.horario.toUtc().isAfter(ahora.toUtc())) continue;
    final d = diaDe(clase.horario);
    final clave = DateTime.utc(d.anio, d.mes, d.dia);
    plazas[clave] = (plazas[clave] ?? 0) + clase.aforo;
    final confirmadas = clase.confirmadas.clamp(0, clase.aforo);
    ocupadas[clave] = (ocupadas[clave] ?? 0) + confirmadas;
  }

  return {
    for (final entrada in plazas.entries)
      entrada.key: _estado(
        total: entrada.value,
        ocupadas: ocupadas[entrada.key] ?? 0,
      ),
  };
}

EstadoOcupacionDia _estado({required int total, required int ocupadas}) {
  if (ocupadas <= 0) return EstadoOcupacionDia.libre;
  if (ocupadas >= total) return EstadoOcupacionDia.completo;
  return EstadoOcupacionDia.parcial;
}
