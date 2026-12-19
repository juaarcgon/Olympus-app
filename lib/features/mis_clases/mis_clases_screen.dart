// Pestaña "Mis clases": las clases que el Usuario tiene reservadas.
//
// Muestra, ordenadas por fecha, las clases por venir (y la que está en curso)
// en las que el Usuario tiene plaza confirmada o está en lista de espera. Es
// solo de lectura: para reservar o cancelar se usa el calendario.
//
// Lee la tabla `reservas` del propio Usuario (la RLS solo le deja ver las
// suyas) con la clase asociada.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/constants.dart';
import '../../core/utils/gym_timezone.dart';

/// Una clase reservada por el Usuario.
class MiClase {
  /// Crea una clase reservada.
  const MiClase({
    required this.horario,
    required this.monitor,
    required this.enEspera,
    required this.posicion,
    required this.cobrar,
  });

  /// Inicio de la clase en hora del gimnasio (Europe/Madrid).
  final DateTime horario;

  /// Monitor de la clase.
  final String monitor;

  /// Si el Usuario está en lista de espera (sin plaza confirmada).
  final bool enEspera;

  /// Posición en la lista de espera; `null` si tiene plaza.
  final int? posicion;

  /// Si la clase no sale del bono y se cobra aparte en el gimnasio.
  final bool cobrar;
}

/// Reservas del Usuario de las clases que no han terminado, por fecha.
final misClasesProvider = FutureProvider<List<MiClase>>((ref) async {
  final client = Supabase.instance.client;
  final userId = client.auth.currentUser?.id;
  if (userId == null) return const <MiClase>[];

  // Se incluye la clase en curso: empezó hace menos de su duración.
  final desde = DateTime.now().toUtc().subtract(
    const Duration(hours: kDuracionFranjaHoras),
  );

  final rows = await client
      .from('reservas')
      .select('status, posicion, cobrar, clases!inner(horario, monitor)')
      .eq('user_id', userId)
      .gt('clases.horario', desde.toIso8601String());

  final clases = <MiClase>[
    for (final row in (rows as List).cast<Map<String, dynamic>>())
      MiClase(
        horario: utcAHoraGimnasio(
          DateTime.parse((row['clases'] as Map)['horario'] as String),
        ),
        monitor: ((row['clases'] as Map)['monitor'] as String?) ?? '',
        enEspera: row['status'] == 'espera',
        posicion: (row['posicion'] as num?)?.toInt(),
        cobrar: row['cobrar'] == true,
      ),
  ]..sort((a, b) => a.horario.compareTo(b.horario));
  return clases;
});

const _dias = [
  'lunes',
  'martes',
  'miércoles',
  'jueves',
  'viernes',
  'sábado',
  'domingo',
];

const _meses = [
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

/// Pantalla de la pestaña "Mis clases".
class MisClasesScreen extends ConsumerWidget {
  /// Crea la pantalla.
  const MisClasesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clases = ref.watch(misClasesProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Mis clases')),
      body: clases.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 16),
                const Text(
                  'No se han podido cargar tus clases.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => ref.invalidate(misClasesProvider),
                  child: const Text('Reintentar'),
                ),
              ],
            ),
          ),
        ),
        data: (lista) => RefreshIndicator(
          onRefresh: () => ref.refresh(misClasesProvider.future),
          child: lista.isEmpty
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    Padding(
                      padding: EdgeInsets.all(32),
                      child: Text(
                        'No tienes ninguna clase reservada.\n'
                        'Reserva desde el calendario.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                )
              : ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  itemCount: lista.length + 1,
                  itemBuilder: (context, i) {
                    if (i == 0) return _Resumen(lista: lista);
                    return _TarjetaClase(clase: lista[i - 1]);
                  },
                ),
        ),
      ),
    );
  }
}

/// Cabecera con el recuento de clases reservadas.
class _Resumen extends StatelessWidget {
  const _Resumen({required this.lista});

  final List<MiClase> lista;

  @override
  Widget build(BuildContext context) {
    final confirmadas = lista.where((c) => !c.enEspera).length;
    final espera = lista.length - confirmadas;
    final texto = StringBuffer(
      confirmadas == 1 ? '1 clase reservada' : '$confirmadas clases reservadas',
    );
    if (espera > 0) {
      texto.write(
        espera == 1
            ? ' · 1 en lista de espera'
            : ' · $espera en lista de espera',
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        texto.toString(),
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
  }
}

/// Tarjeta de una clase reservada.
class _TarjetaClase extends StatelessWidget {
  const _TarjetaClase({required this.clase});

  final MiClase clase;

  @override
  Widget build(BuildContext context) {
    final h = clase.horario;
    final fecha = '${_dias[h.weekday - 1]} ${h.day} de ${_meses[h.month - 1]}';
    final hora =
        '${h.hour.toString().padLeft(2, '0')}:${h.minute.toString().padLeft(2, '0')}';
    final scheme = Theme.of(context).colorScheme;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fecha[0].toUpperCase() + fecha.substring(1),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text('$hora · Monitor: ${clase.monitor}'),
                  if (clase.cobrar)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'No sale de tu bono: se cobra en el gimnasio',
                        style: TextStyle(color: Colors.orange.shade800),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Chip(
              avatar: Icon(
                clase.enEspera ? Icons.hourglass_empty : Icons.check_circle,
                size: 18,
                color: clase.enEspera ? null : scheme.primary,
              ),
              label: Text(
                clase.enEspera
                    ? 'Espera ${clase.posicion ?? ''}'.trim()
                    : 'Confirmada',
              ),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}
