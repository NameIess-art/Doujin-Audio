const List<String> asmrApiDomains = [
  'https://api.asmr-300.com',
  'https://api.asmr-200.com',
  'https://api.asmr-100.com',
  'https://api.asmr.one',
];

bool isAsmrApiHost(String host) => asmrApiDomains.any(
  (domain) => Uri.parse(domain).host == host.toLowerCase(),
);

final japaneseAsmrBaseUri = Uri.parse('https://earaasmr.com/');

Uri japaneseAsmrSearchUri({
  Uri? baseUri,
  required String keyword,
  required int pageSize,
  int page = 1,
}) => (baseUri ?? japaneseAsmrBaseUri)
    .resolve('api/jp-asmr/search')
    .replace(
      queryParameters: {
        'q': keyword.trim(),
        'limit': '$pageSize',
        'offset': '${(page - 1) * pageSize}',
        'sort': 'release',
      },
    );
