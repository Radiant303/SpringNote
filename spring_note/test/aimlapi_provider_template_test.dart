import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spring_note/core/models/provider_config.dart';
import 'package:spring_note/core/services/ai_client_service.dart';

void main() {
  const service = AiClientService();

  test(
    'AI/ML API template is listed and pre-fills the OpenAI-compatible endpoint',
    () {
      expect(ProviderConfig.templateNames, contains('AI/ML API'));

      final provider = ProviderConfig.template('AI/ML API');
      expect(provider.name, 'AI/ML API');
      expect(provider.protocol, 'openaiCompatible');
      expect(provider.apiKey, isEmpty);
      expect(provider.baseUrl, 'https://api.aimlapi.com/v1');
      expect(provider.apiPath, '/chat/completions');
      expect(provider.id, startsWith('ai-ml-api-'));
      expect(provider.models.map((model) => model.modelId), [
        'openai/gpt-4.1-mini',
        'anthropic/claude-sonnet-4.6',
      ]);
      for (final model in provider.models) {
        expect(model.inputModes, contains('image'));
      }

      final endpoint = Uri.parse('${provider.baseUrl}${provider.apiPath}');
      expect(endpoint.scheme, 'https');
      expect(endpoint.host, 'api.aimlapi.com');

      expect(ProviderConfig.template('aimlapi').baseUrl, provider.baseUrl);
    },
  );

  test(
    'AI/ML API key is sent to the configured host only, not on redirect',
    () async {
      final foreignHits = <String?>[];
      final foreign = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => foreign.close(force: true));
      foreign.listen((request) async {
        foreignHits.add(request.headers.value(HttpHeaders.authorizationHeader));
        await request.drain<void>();
        request.response.statusCode = 200;
        request.response.headers.contentType = ContentType.parse(
          'text/event-stream',
        );
        request.response.write('data: [DONE]\n\n');
        await request.response.close();
      });

      String? capturedAuthorization;
      String? capturedPath;
      Map<String, Object?>? capturedBody;
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((request) async {
        capturedPath = request.uri.path;
        capturedAuthorization = request.headers.value(
          HttpHeaders.authorizationHeader,
        );
        capturedBody =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, Object?>;
        request.response.statusCode = HttpStatus.temporaryRedirect;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${foreign.port}/v1/chat/completions',
        );
        await request.response.close();
      });

      final template = ProviderConfig.template('AI/ML API');
      final result = await service.testProviderConnectionStream(
        appDataDir: '.',
        apiLogEnabled: false,
        language: 'en',
        provider: template.copyWith(
          apiKey: 'test-key',
          baseUrl: 'http://127.0.0.1:${origin.port}/v1',
        ),
        model: template.models.first,
      );

      expect(capturedPath, '/v1/chat/completions');
      expect(capturedAuthorization, 'Bearer test-key');
      expect(capturedBody?['model'], 'openai/gpt-4.1-mini');
      expect(result.ok, isFalse);
      expect(result.errorCode, 'stream_http_error');
      expect(foreignHits, isEmpty);
    },
  );
}
