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
