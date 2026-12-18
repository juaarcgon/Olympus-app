// Entidad de dominio Apuntado para la app Olympus.
//
// Representa a un Usuario apuntado a una Clase (confirmado o en lista de espera)
// con su nombre y apellidos. Todos los Usuarios autenticados pueden ver la
// lista de apuntados de una Clase a través de la RPC `apuntados_clase`
// (migración 0014), que solo expone nombre, apellidos, estado y posición.
// Modelo de dominio puro e inmutable.

import 'reserva.dart';

/// Usuario apuntado a una Clase (confirmado o en espera), con su nombre.
class Apuntado {
  const Apuntado({
    required this.userId,
    required this.nombre,
    required this.apellidos,
    required this.status,
    this.posicion,
    this.esSuelto = false,
    this.bonoAgotado = false,
  });

  /// Id del Usuario apuntado.
  final String userId;

  /// Nombre del Usuario apuntado.
  final String nombre;

  /// Apellidos del Usuario apuntado.
  final String apellidos;

  /// Estado del apuntado: confirmada o en espera.
  final ReservaStatus status;

  /// Posición FIFO en la lista de espera; `null` si está confirmado.
  final int? posicion;

  /// Si paga por clase suelta (hay que cobrarle). Solo viene a `true` cuando
  /// quien consulta es superadministrador; para el resto es siempre `false`.
  final bool esSuelto;

  /// Si esta plaza, ya pagada con bono, es la última clase del bono del
  /// Usuario (su saldo es 0). No implica cobrar esta clase. Solo viene a `true`
  /// para el superadministrador (migración 0030).
  final bool bonoAgotado;

  /// Nombre completo "nombre apellidos" (sin espacios sobrantes).
  String get nombreCompleto => '$nombre $apellidos'.trim();

  /// Indica si el apuntado ocupa una plaza confirmada.
  bool get esConfirmado => status == ReservaStatus.confirmada;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Apuntado &&
          runtimeType == other.runtimeType &&
          userId == other.userId &&
          nombre == other.nombre &&
          apellidos == other.apellidos &&
          status == other.status &&
          posicion == other.posicion &&
          esSuelto == other.esSuelto &&
          bonoAgotado == other.bonoAgotado);

  @override
  int get hashCode => Object.hash(
    userId,
    nombre,
    apellidos,
    status,
    posicion,
    esSuelto,
    bonoAgotado,
  );

  @override
  String toString() =>
      'Apuntado(userId: $userId, nombre: $nombreCompleto, '
      'status: ${status.valor}, posicion: $posicion)';
}
