import 'package:flutter_test/flutter_test.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/structured_address_importer.dart';

void main() {
  final importer = StructuredAddressImporter();

  test('CSV columns map street number neighborhood city and state separately', () {
    const csv = 'index,codigo_entrega,logradouro,numero_teste_nao_validado,bairro_referencia,cidade,uf,cep,observacao\n'
        '0,1,Avenida Paulista,100,Bela Vista,São Paulo,SP,,Número gerado para teste';

    final rows = importer.parse(csv);

    expect(rows, hasLength(1));
    final address = rows!.single.address;
    expect(rows.single.trackingCode, '1');
    expect(address.street, 'Avenida Paulista');
    expect(address.number, '100');
    expect(address.neighborhood, 'Bela Vista');
    expect(address.city, 'São Paulo');
    expect(address.state, 'SP');
    expect(address.cep, isNull);
    expect(address.formatted, 'Avenida Paulista, 100, Bela Vista, São Paulo, SP');
    expect(address.validation, ValidationStatus.needsReview);
  });

  test('tab-delimited OSM export keeps quoted names and supplied coordinates', () {
    const tsv = 'name\taddr:street\taddr:housenumber\taddr:suburb\taddr:city\taddr:state\taddr:postcode\tlat\tlon\n'
        '"Mercado, Central"\tAvenida Paulista\t1578\tBela Vista\tSão Paulo\tSão Paulo\t01310-200\t-23.5614\t-46.6559';

    final rows = importer.parse(tsv);

    expect(rows, hasLength(1));
    final row = rows!.single;
    expect(row.recipient, 'Mercado, Central');
    expect(row.address.street, 'Avenida Paulista');
    expect(row.address.number, '1578');
    expect(row.address.neighborhood, 'Bela Vista');
    expect(row.address.city, 'São Paulo');
    expect(row.address.state, 'São Paulo');
    expect(row.address.cep, '01310-200');
    expect(row.address.latitude, -23.5614);
    expect(row.address.longitude, -46.6559);
    expect(row.address.validation, ValidationStatus.confirmed);
  });

  test('semicolon CSV supports quoted fields containing delimiters', () {
    const csv = 'nome;logradouro;numero;bairro;cidade;uf;latitude;longitude\n'
        '"Loja; Matriz";Rua das Flores;42;Centro;Curitiba;PR;-25.4284;-49.2733';

    final rows = importer.parse(csv);

    expect(rows, hasLength(1));
    expect(rows!.single.recipient, 'Loja; Matriz');
    expect(rows.single.address.street, 'Rua das Flores');
    expect(rows.single.address.number, '42');
    expect(rows.single.address.validation, ValidationStatus.confirmed);
  });

  test('imports 600 OSM-style establishments with coordinates and no house number', () {
    final tsv = StringBuffer(
      'name\tshop\taddr:street\taddr:housenumber\taddr:suburb\t'
      'addr:city\taddr:state\taddr:postcode\tlat\tlon\n',
    );
    for (var i = 0; i < 600; i++) {
      final latitude = (-23.55 - i * 0.00001).toStringAsFixed(5);
      final longitude = (-46.63 - i * 0.00001).toStringAsFixed(5);
      tsv.writeln(
        'Estabelecimento $i\tconvenience\tRua de Teste\t\tCentro\t'
        'São Paulo\tSP\t\t$latitude\t$longitude',
      );
    }

    final rows = importer.parse(tsv.toString());

    expect(rows, hasLength(600));
    expect(rows!.every((row) => row.address.number == null), isTrue);
    expect(
      rows.every((row) => row.address.validation == ValidationStatus.confirmed),
      isTrue,
    );
    expect(rows.first.recipient, 'Estabelecimento 0');
    expect(rows.first.address.cep, isNull);
    expect(rows.first.address.latitude, -23.55);
    expect(rows.last.address.longitude, -46.63599);
  });

  test('imports named OSM points with coordinates but no street address', () {
    const tsv = 'name\tshop\tlat\tlon\n'
        '"Mercado Central"\tconvenience\t-23.5505\t-46.6333';

    final rows = importer.parse(tsv);

    expect(rows, hasLength(1));
    final row = rows!.single;
    expect(row.recipient, 'Mercado Central');
    expect(row.address.raw, 'Mercado Central');
    expect(row.address.street, isNull);
    expect(row.address.number, isNull);
    expect(row.address.latitude, -23.5505);
    expect(row.address.longitude, -46.6333);
    expect(row.address.validation, ValidationStatus.confirmed);
  });

  test('plain multiline OCR text is left for the existing parser', () {
    const text = 'Rua das Flores, 42\nAvenida Central, 100';

    expect(importer.parse(text), isNull);
  });

  test('structured row without house number or coordinates needs review', () {
    const csv = 'logradouro,bairro,cidade,uf\n'
        'Rua das Flores,Centro,Curitiba,PR';

    final rows = importer.parse(csv);

    expect(rows, hasLength(1));
    expect(rows!.single.address.number, isNull);
    expect(rows.single.address.validation, ValidationStatus.needsReview);
  });
}
