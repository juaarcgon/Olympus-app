// Filtrado del listado de Usuarios del panel de administración.
//
// Lógica pura y en memoria: el panel ya carga todos los Usuarios, así que la
// búsqueda no hace llamadas al backend. La búsqueda no distingue mayúsculas ni
// tildes ("jose" encuentra "José") y busca en nombre, apellidos y correo. Si se
// escriben varias palabras, deben aparecer todas ("juan garcia").

import '../../profile/domain/entities/profile.dart';

/// Filtro rápido del listado de Usuarios.
enum FiltroUsuarios {
  /// Todos los Usuarios.
  todos('Todos'),

  /// Usuarios con el bono vacío (saldo 0): los que hay que activar.
  sinClases('Sin clases'),

  /// Usuarios que pagan por clase suelta (sin bono).
  sueltos('Por clase'),

  /// Usuarios suspendidos.
  suspendidos('Suspendidos');

  const FiltroUsuarios(this.etiqueta);

  /// Texto que se muestra en el chip del filtro.
  final String etiqueta;
}

/// Devuelve los [usuarios] que cumplen el [filtro] y la [busqueda], en el
/// mismo orden en que llegan.
List<Profile> filtrarUsuarios(
  List<Profile> usuarios, {
  String busqueda = '',
  FiltroUsuarios filtro = FiltroUsuarios.todos,
}) {
  final palabras = normalizarTexto(
    busqueda,
  ).split(' ').where((p) => p.isNotEmpty).toList(growable: false);

  return usuarios
      .where((u) {
        final cumpleFiltro = switch (filtro) {
          FiltroUsuarios.todos => true,
          // Un cliente suelto no tiene bono: no cuenta como "sin clases".
          FiltroUsuarios.sinClases => !u.esSuelto && u.saldoClases <= 0,
          FiltroUsuarios.sueltos => u.esSuelto,
          FiltroUsuarios.suspendidos => !u.estaActivo,
        };
        if (!cumpleFiltro) return false;
        if (palabras.isEmpty) return true;

        final texto = normalizarTexto('${u.nombre} ${u.apellidos} ${u.email}');
        return palabras.every(texto.contains);
      })
      .toList(growable: false);
}

/// Pasa [texto] a minúsculas, quita las tildes y la diéresis y reduce los
/// espacios repetidos, para comparar sin distinguir esos detalles.
String normalizarTexto(String texto) {
  const conTilde = 'áàäâãéèëêíìïîóòöôõúùüûñç';
  const sinTilde = 'aaaaaeeeeiiiiooooouuuunc';
  final buffer = StringBuffer();
  for (final rune in texto.toLowerCase().runes) {
    final caracter = String.fromCharCode(rune);
    final indice = conTilde.indexOf(caracter);
    buffer.write(indice >= 0 ? sinTilde[indice] : caracter);
  }
  return buffer.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
}
