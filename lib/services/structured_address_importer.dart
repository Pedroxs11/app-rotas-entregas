import '../domain/models.dart';
import 'address_parser.dart';

class StructuredAddressRow {
  final String raw;
  final AddressData address;
  final String? recipient;
  final String? trackingCode;

  const StructuredAddressRow({
    required this.raw,
    required this.address,
    this.recipient,
    this.trackingCode,
  });
}

/// Reads spreadsheet exports whose columns already identify address fields.
/// Plain text/OCR imports continue through AddressParser unchanged.
class StructuredAddressImporter {
  final AddressParser _fallbackParser;

  StructuredAddressImporter({AddressParser? fallbackParser})
      : _fallbackParser = fallbackParser ?? AddressParser();

  List<StructuredAddressRow>? parse(String text) {
    final lines = text.replaceFirst('\uFEFF', '').split(RegExp(r'\r\n?|\n'));
    final headerLineIndex = lines.indexWhere((line) => line.trim().isNotEmpty);
    if (headerLineIndex < 0) return null;

    final headerLine = lines[headerLineIndex];
    final delimiter = _detectDelimiter(headerLine);
    if (delimiter == null) return null;

    final headers = _splitRecord(headerLine, delimiter)
        .map(_normalizeHeader)
        .toList(growable: false);
    final columns = _Columns.fromHeaders(headers);

    final hasCoordinateColumns =
        columns.latitude != null && columns.longitude != null;
    // OSM points of interest often have a reliable map pin but no mapped
    // street address. A named establishment with coordinates is still a
    // usable delivery destination, so allow that structured shape as well.
    if (columns.street == null &&
        columns.fullAddress == null &&
        !(columns.recipient != null && hasCoordinateColumns)) {
      return null;
    }
    final hasAddressContext = columns.number != null ||
        columns.neighborhood != null ||
        columns.city != null ||
        columns.state != null ||
        columns.cep != null ||
        hasCoordinateColumns;
    if (columns.street != null &&
        !hasAddressContext &&
        columns.fullAddress == null) {
      return null;
    }

    final rows = <StructuredAddressRow>[];
    for (var lineIndex = headerLineIndex + 1;
        lineIndex < lines.length;
        lineIndex++) {
      final line = lines[lineIndex];
      if (line.trim().isEmpty) continue;

      final cells = _splitRecord(line, delimiter);
      if (cells.every((cell) => cell.trim().isEmpty)) continue;

      final street = _value(cells, columns.street);
      final fullAddress = _value(cells, columns.fullAddress);
      final latitude = _coordinate(_value(cells, columns.latitude), -90, 90);
      final longitude = _coordinate(_value(cells, columns.longitude), -180, 180);
      final recipient = _nullable(_value(cells, columns.recipient));
      final hasCoordinates = latitude != null && longitude != null;
      if (street.isEmpty &&
          fullAddress.isEmpty &&
          !(recipient != null && hasCoordinates)) {
        continue;
      }

      final explicitNumber = _normalizeNumber(_value(cells, columns.number));
      final neighborhood = _nullable(_value(cells, columns.neighborhood));
      final city = _nullable(_value(cells, columns.city));
      final state = _nullable(_value(cells, columns.state));
      final cep = _normalizeCep(_value(cells, columns.cep));
      final complement = _nullable(_value(cells, columns.complement));
      final trackingCode = _nullable(_value(cells, columns.trackingCode));

      final fallback = street.isEmpty && fullAddress.isNotEmpty
          ? _fallbackParser.parse(fullAddress)
          : null;
      final resolvedStreet = _nullable(street) ?? fallback?.street;
      final number = explicitNumber ?? fallback?.number;
      final resolvedNeighborhood = neighborhood ?? fallback?.neighborhood;
      final resolvedCity = city ?? fallback?.city;
      final resolvedState = state ?? fallback?.state;
      final resolvedCep = cep ?? fallback?.cep;
      final resolvedComplement = complement ?? fallback?.complement;
      final formattedAddress = [
        resolvedStreet,
        number,
        resolvedComplement,
        resolvedNeighborhood,
        resolvedCity,
        resolvedState,
        resolvedCep,
      ].whereType<String>().where((part) => part.isNotEmpty).join(', ');
      if ((resolvedStreet == null || resolvedStreet.isEmpty) &&
          !(recipient != null && hasCoordinates)) {
        continue;
      }
      // Keep the business name as the searchable/display fallback when the
      // source contains only a name and coordinates, without fabricating a
      // street or house number.
      final raw = formattedAddress.isNotEmpty
          ? formattedAddress
          : fullAddress.isNotEmpty
              ? fullAddress
              : recipient ?? 'Localização por coordenadas';


      final hasCompleteStreetAddress = number != null &&
          number.isNotEmpty &&
          resolvedCity != null &&
          resolvedCity.isNotEmpty &&
          resolvedState != null &&
          resolvedState.isNotEmpty;
      final unverifiedNumberColumn = columns.numberHeader != null &&
          _isUnverifiedNumberHeader(columns.numberHeader!);
      final confirmed = !unverifiedNumberColumn &&
          (hasCoordinates || hasCompleteStreetAddress);
      final confidence = confirmed
          ? (hasCoordinates ? 1.0 : resolvedCep != null ? .98 : .90)
          : .55;

      final address = AddressData(
        raw: raw.isEmpty ? fullAddress : raw,
        street: resolvedStreet,
        number: number,
        complement: resolvedComplement,
        neighborhood: resolvedNeighborhood,
        city: resolvedCity,
        state: resolvedState,
        cep: resolvedCep,
        latitude: latitude,
        longitude: longitude,
        confidence: confidence,
        validation: confirmed
            ? ValidationStatus.confirmed
            : ValidationStatus.needsReview,
      );

      rows.add(StructuredAddressRow(
        raw: address.raw,
        address: address,
        recipient: recipient,
        trackingCode: trackingCode,
      ));
    }

    return rows;
  }

  String _value(List<String> cells, int? index) {
    if (index == null || index < 0 || index >= cells.length) return '';
    return cells[index].trim();
  }

  String? _nullable(String value) => value.trim().isEmpty ? null : value.trim();

  String? _normalizeNumber(String value) {
    final cleaned = value
        .trim()
        .replaceFirst(
          RegExp(r'^(?:n[º°o]?|numero|number)\.?\s*', caseSensitive: false),
          '',
        )
        .trim();
    if (cleaned.isEmpty ||
        RegExp(r'^(?:s\s*/?\s*n|sem numero|n/?a|-)$',
                caseSensitive: false)
            .hasMatch(cleaned)) {
      return null;
    }
    return cleaned;
  }

  String? _normalizeCep(String value) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.length != 8) return null;
    final prefix = digits.substring(0, 5);
    final suffix = digits.substring(5);
    return '$prefix-$suffix';
  }

  double? _coordinate(String value, double min, double max) {
    final parsed = double.tryParse(value.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed < min || parsed > max) {
      return null;
    }
    return parsed;
  }

  bool _isUnverifiedNumberHeader(String header) =>
      header.contains('teste') ||
      header.contains('nao validado') ||
      header.contains('nao confirmado') ||
      header.contains('gerado');

  String _normalizeHeader(String value) => value
      .replaceAll('\uFEFF', '')
      .toLowerCase()
      .replaceAll(RegExp(r'[áàâãä]'), 'a')
      .replaceAll(RegExp(r'[éèêë]'), 'e')
      .replaceAll(RegExp(r'[íìîï]'), 'i')
      .replaceAll(RegExp(r'[óòôõö]'), 'o')
      .replaceAll(RegExp(r'[úùûü]'), 'u')
      .replaceAll('ç', 'c')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  String? _detectDelimiter(String line) {
    const candidates = [',', ';', '\t'];
    var bestDelimiter = '';
    var bestCount = 0;
    for (final candidate in candidates) {
      final count = _countOutsideQuotes(line, candidate);
      if (count > bestCount) {
        bestCount = count;
        bestDelimiter = candidate;
      }
    }
    return bestCount == 0 ? null : bestDelimiter;
  }

  int _countOutsideQuotes(String line, String delimiter) {
    var quoted = false;
    var count = 0;
    for (var i = 0; i < line.length; i++) {
      final char = line[i];
      if (char == '"') {
        if (quoted && i + 1 < line.length && line[i + 1] == '"') {
          i++;
        } else {
          quoted = !quoted;
        }
      } else if (char == delimiter && !quoted) {
        count++;
      }
    }
    return count;
  }

  List<String> _splitRecord(String line, String delimiter) {
    final fields = <String>[];
    final field = StringBuffer();
    var quoted = false;
    for (var i = 0; i < line.length; i++) {
      final char = line[i];
      if (char == '"') {
        if (quoted && i + 1 < line.length && line[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = !quoted;
        }
      } else if (char == delimiter && !quoted) {
        fields.add(field.toString().trim());
        field.clear();
      } else {
        field.write(char);
      }
    }
    fields.add(field.toString().trim());
    return fields;
  }
}

class _Columns {
  final int? street;
  final int? fullAddress;
  final int? number;
  final String? numberHeader;
  final int? complement;
  final int? neighborhood;
  final int? city;
  final int? state;
  final int? cep;
  final int? latitude;
  final int? longitude;
  final int? recipient;
  final int? trackingCode;

  const _Columns({
    this.street,
    this.fullAddress,
    this.number,
    this.numberHeader,
    this.complement,
    this.neighborhood,
    this.city,
    this.state,
    this.cep,
    this.latitude,
    this.longitude,
    this.recipient,
    this.trackingCode,
  });

  factory _Columns.fromHeaders(List<String> headers) {
    int? find(Set<String> aliases) {
      final index = headers.indexWhere(aliases.contains);
      return index < 0 ? null : index;
    }

    final numberIndex = headers.indexWhere((header) =>
        {
          'numero',
          'number',
          'house number',
          'housenumber',
          'addr housenumber',
          'numero teste nao validado',
          'numero nao validado',
        }.contains(header) ||
        header.contains('housenumber'));
    return _Columns(
      street: find({
        'logradouro',
        'street',
        'addr street',
        'address street',
        'rua',
      }),
      fullAddress: find({
        'endereco',
        'endereco completo',
        'address',
        'full address',
        'formatted address',
      }),
      number: numberIndex < 0 ? null : numberIndex,
      numberHeader: numberIndex < 0 ? null : headers[numberIndex],
      complement: find({
        'complemento',
        'complement',
        'unit',
        'addr unit',
        'apartment',
      }),
      neighborhood: find({
        'bairro',
        'bairro referencia',
        'neighborhood',
        'neighbourhood',
        'suburb',
        'addr suburb',
        'district',
        'borough',
      }),
      city: find({
        'cidade',
        'city',
        'municipio',
        'municipality',
        'town',
        'village',
        'addr city',
      }),
      state: find({
        'uf',
        'estado',
        'state',
        'addr state',
        'province',
      }),
      cep: find({
        'cep',
        'postcode',
        'postal code',
        'zip',
        'zipcode',
        'addr postcode',
      }),
      latitude: find({'latitude', 'lat'}),
      longitude: find({'longitude', 'lon', 'lng'}),
      recipient: find({'nome', 'name', 'estabelecimento', 'business name'}),
      trackingCode: find({
        'codigo entrega',
        'tracking code',
        'codigo rastreio',
        'tracking id',
      }),
    );
  }
}
