/// Constantes centrales del Sistema (Olympus).
///
/// Agrupa los límites e invariantes configurables del dominio descritos en el
/// diseño (`core/config`). Mantenerlos aquí evita "números mágicos" dispersos
/// por la base de código y facilita ajustarlos en el futuro sin romper la
/// estructura existente.
library;

/// Saldo máximo de clases del bono de un Usuario.
///
/// Un bono completo otorga diez (10) clases. El `saldo_clases` nunca debe
/// superar este valor (Req 4.4, 8.10).
const int kBonoMax = 10;

/// Saldo de clases con el que empieza una cuenta recién registrada.
///
/// Cero (0): el bono empieza vacío y el gimnasio lo carga cuando el socio
/// paga (`restablecer_bono` / `ajustar_bono`). Espejo del trigger de alta de
/// la migración 0018 (Req 1.2).
const int kBonoInicial = 0;

/// Saldo mínimo de clases del bono de un Usuario.
///
/// El `saldo_clases` nunca debe ser inferior a cero (0) (Req 4.4, 8.10).
const int kBonoMin = 0;

/// Aforo máximo configurable de una Clase.
///
/// Límite superior del número de plazas de una Clase. Su valor actual es diez
/// (10) y puede aumentarse en el futuro sin cambiar la estructura (Req 8.1).
const int kAforoMax = 10;

/// Aforo mínimo de una Clase.
///
/// Límite inferior del número de plazas de una Clase. Una Clase debe ofrecer al
/// menos una (1) plaza (Req 8.1).
const int kAforoMin = 1;

/// Número máximo de Usuarios en la Lista_De_Espera de una Clase.
///
/// Su valor es veinte (20) (Req 8.12).
const int kWaitlistMax = 20;

/// Longitud mínima exigida a una contraseña.
///
/// Las contraseñas deben tener al menos ocho (8) caracteres (Req 1.6, 9.6).
const int kPasswordMinLength = 8;

/// Antelación mínima (en horas) para que una cancelación conlleve reembolso.
///
/// Cancelar con dos (2) horas o más de antelación respecto al Horario_Clase
/// reembolsa una (1) clase; con menos antelación no hay reembolso (Req 8.7, 8.8).
const int kCancelacionHoras = 2;

/// Antelación de cancelación por defecto, en minutos (2 h).
///
/// El administrador puede cambiarla (migración 0022, tabla configuracion);
/// este valor se usa mientras no se haya leído la configuración del servidor.
const int kCancelacionMinutosPorDefecto = kCancelacionHoras * 60;

/// Antelación mínima configurable para cancelar con reembolso, en minutos.
const int kCancelacionMinutosMin = 5;

/// Antelación máxima configurable para cancelar con reembolso, en minutos
/// (24 h).
const int kCancelacionMinutosMax = 24 * 60;

/// Caducidad por defecto del bono: meses (migración 0027).
///
/// Junto con [kCaducidadBonoDiasPorDefecto] da "1 mes y 1 semana". El
/// administrador puede cambiarla (tabla configuracion).
const int kCaducidadBonoMesesPorDefecto = 1;

/// Caducidad por defecto del bono: días que se suman a los meses.
const int kCaducidadBonoDiasPorDefecto = 7;

/// Máximo de meses configurable para la caducidad del bono.
const int kCaducidadBonoMesesMax = 24;

/// Máximo de días configurable para la caducidad del bono.
const int kCaducidadBonoDiasMax = 365;

/// Duración fija de cada franja de Clase, en horas.
///
/// Las Clases se generan en franjas consecutivas de una (1) hora. Un rango de
/// 10:00 a 12:00, por ejemplo, produce dos franjas: 10:00–11:00 y 11:00–12:00.
const int kDuracionFranjaHoras = 1;

/// Comprueba si [horario] es una hora de inicio de clase válida.
///
/// Se admite cualquier hora y minuto (p. ej. 9:15); solo se exige que no haya
/// segundos ni milisegundos.
bool esHorarioClaseValido(DateTime horario) {
  return horario.second == 0 && horario.millisecond == 0;
}

/// Monitores que se pueden asignar a una clase. El primero es el que viene
/// elegido por defecto (y el de las clases generadas automáticamente).
const List<String> kMonitores = ['Vidal', 'Cristina'];

/// Monitor elegido por defecto al crear una clase.
const String kMonitorPorDefecto = 'Vidal';

/// Comprueba si [aforo] está dentro del rango permitido de una Clase (Req 8.1).
///
/// Devuelve `true` si y solo si `kAforoMin <= aforo <= kAforoMax` (actualmente
/// 1..10). Espejo en el cliente del `CHECK (aforo BETWEEN 1 AND 10)` de la
/// tabla `clases`, la última línea de defensa en la base de datos.
bool esAforoValido(int aforo) => aforo >= kAforoMin && aforo <= kAforoMax;
