#if canImport(XCTest)
    import Foundation
    import Synchronization
    import XCTest
    @testable import AIProcessingCore

    final class OpenAICompatibleRemoteTextProcessorTests: XCTestCase {
        override func setUp() {
            super.setUp()
            StubURLProtocol.requestHandler = nil
        }

        #if os(macOS)
        func testRealLocalHTTPTransportHandlesSuccessAndRateLimit() async throws {
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-u", "-c", """
                import http.server, json
                class Handler(http.server.BaseHTTPRequestHandler):
                    def do_POST(self):
                        payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        valid = (self.path == '/v1/chat/completions' and
                                 self.headers.get('Authorization') == 'Bearer test-key' and
                                 payload.get('model') == 'model' and
                                 any('Cortexa local HTTP test' in m.get('content', '') for m in payload.get('messages', [])))
                        is_second = any(m.get('role') == 'user' and 'second' in m.get('content', '') for m in payload.get('messages', []))
                        status = (429 if is_second else 200) if valid else 400
                        body = (b'{"choices":[{"message":{"content":"Cortexa local HTTP test"}}]}'
                                if status == 200 else b'private response body')
                        self.send_response(status)
                        self.send_header('Content-Length', str(len(body)))
                        self.end_headers()
                        self.wfile.write(body)
                    def log_message(self, *args): pass
                server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
                server.timeout = 10
                print(server.server_address[1], flush=True)
                server.handle_request()
                server.handle_request()
                """]
            let output = Pipe()
            server.standardOutput = output
            try server.run()
            defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
            var portData = Data()
            while portData.count < 8 {
                let byte = output.fileHandleForReading.readData(ofLength: 1)
                guard !byte.isEmpty else { break }
                if byte == Data([10]) { break }
                portData.append(byte)
            }
            let port = try XCTUnwrap(Int(String(decoding: portData, as: UTF8.self)))
            let configuration = AIRemoteProviderConfiguration(
                id: "local-test", preset: .openRouter, displayName: "Local test",
                baseURLString: "http://127.0.0.1:\(port)/v1",
                discoveredModels: [AIRemoteModel(id: "model", displayName: "Model")])
            let provider = OpenAICompatibleRemoteTextProcessor(
                configuration: configuration,
                credentialProvider: TestRemoteProviderCredentialStore(apiKey: "test-key"),
                session: URLSession(configuration: .ephemeral))
            let model = try XCTUnwrap(provider.models().first)
            let service = AIProcessingService(providers: [provider])
            let settings = AIProcessingConfiguration(enabled: true, selectedModelID: model.id)
            let success = await service.process(AIProcessingRequest(
                text: "Cortexa local HTTP test", stage: .final, locale: Locale(identifier: "en_US"),
                configuration: settings))
            guard case .processed(let processed, _) = success else {
                return XCTFail("Expected a successful HTTP completion, got \(success)")
            }
            XCTAssertEqual(processed, "Cortexa local HTTP test")
            let outcome = await service.process(AIProcessingRequest(
                text: "Cortexa local HTTP test second", stage: .final, locale: Locale(identifier: "en_US"),
                configuration: settings))
            guard case .httpFailure(let text, _, let status) = outcome else {
                return XCTFail("Expected a retryable HTTP 429 fallback, got \(outcome)")
            }
            XCTAssertEqual(text, "Cortexa local HTTP test second")
            XCTAssertEqual(status, 429)
            XCTAssertTrue(outcome.isRetryableHTTPFailure)
            XCTAssertFalse((outcome.diagnosticMessage ?? "").contains("private response body"))
            server.waitUntilExit()
            XCTAssertEqual(server.terminationStatus, 0)
        }
        #endif

        func testProviderErrorsDoNotExposeResponseBody() async throws {
            let session = makeSession()
            StubURLProtocol.requestHandler = { request in
                let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 429,
                                               httpVersion: nil, headerFields: nil)!
                return (response, Data("private dictated text and secret".utf8))
            }
            let configuration = AIRemoteProviderConfiguration(
                id: "openrouter", preset: .openRouter, displayName: "OpenRouter",
                baseURLString: "https://openrouter.ai/api/v1",
                discoveredModels: [AIRemoteModel(id: "model", displayName: "Model")])
            let provider = OpenAICompatibleRemoteTextProcessor(
                configuration: configuration,
                credentialProvider: TestRemoteProviderCredentialStore(apiKey: "test-key"), session: session)
            let model = try XCTUnwrap(provider.models().first)
            do {
                _ = try await provider.process(AIProcessingRequest(
                    text: "private dictated text", stage: .final, locale: Locale(identifier: "de_DE"),
                    configuration: AIProcessingConfiguration(enabled: true, selectedModelID: model.id)), model: model)
                XCTFail("Expected HTTP failure")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("429"))
                XCTAssertFalse(error.localizedDescription.contains("private dictated text"))
                XCTAssertFalse(error.localizedDescription.contains("secret"))
            }
            do {
                _ = try await OpenAICompatibleRemoteTextProcessor.discoverModels(
                    configuration: configuration, apiKey: "test-key", session: session)
                XCTFail("Expected HTTP failure")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("429"))
                XCTAssertFalse(error.localizedDescription.contains("private dictated text"))
                XCTAssertFalse(error.localizedDescription.contains("secret"))
            }
        }

        func testHTTPFailuresClassifyRateLimitsAndServerErrorsForRetry() async throws {
            let session = makeSession()
            let configuration = AIRemoteProviderConfiguration(
                id: "openrouter", preset: .openRouter, displayName: "OpenRouter",
                baseURLString: "https://openrouter.ai/api/v1",
                discoveredModels: [AIRemoteModel(id: "model", displayName: "Model")])
            let provider = OpenAICompatibleRemoteTextProcessor(
                configuration: configuration,
                credentialProvider: TestRemoteProviderCredentialStore(apiKey: "test-key"), session: session)
            let model = try XCTUnwrap(provider.models().first)
            let service = AIProcessingService(providers: [provider])
            for status in [401, 429, 503] {
                StubURLProtocol.requestHandler = { request in
                    (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: status,
                                     httpVersion: nil, headerFields: nil)!, Data())
                }
                let result = await service.process(AIProcessingRequest(
                    text: "Rohtext", stage: .live, locale: Locale(identifier: "de_DE"),
                    configuration: AIProcessingConfiguration(
                        enabled: true, selectedModelID: model.id, applyDuringLiveInsertion: true)))
                XCTAssertEqual(result.text, "Rohtext")
                switch (status, result) {
                case (401, .httpFailure(_, _, 401)), (429, .httpFailure(_, _, 429)), (503, .httpFailure(_, _, 503)): break
                default: XCTFail("Unexpected classification for HTTP \(status): \(result)")
                }
            }
        }

        func testDiscoverModelsParsesRemoteCatalog() async throws {
            let session = makeSession()
            StubURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/models")
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")

                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                let data = Data(
                    #"{"data":[{"id":"openai/gpt-4o-mini","name":"GPT-4o Mini"}]}"#.utf8)
                return (response, data)
            }

            let models = try await OpenAICompatibleRemoteTextProcessor.discoverModels(
                configuration: AIRemoteProviderConfiguration(
                    id: "openrouter",
                    preset: .openRouter,
                    displayName: "OpenRouter",
                    baseURLString: "https://openrouter.ai/api/v1"
                ),
                apiKey: "test-key",
                session: session
            )

            XCTAssertEqual(
                models, [AIRemoteModel(id: "openai/gpt-4o-mini", displayName: "GPT-4o Mini")])
        }

        func testProcessUsesRequestModelIdentifier() async throws {
            let session = makeSession()
            StubURLProtocol.requestHandler = { request in
                XCTAssertEqual(
                    request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")

                let requestData = try XCTUnwrap(
                    request.httpBody ?? request.httpBodyStream?.readToEnd())
                let body = try JSONDecoder().decode(RequestBody.self, from: requestData)
                XCTAssertEqual(body.model, "openai/gpt-4o-mini")
                XCTAssertEqual(body.messages.first?.role, "system")
                XCTAssertEqual(body.messages.last?.role, "user")
                XCTAssertTrue(
                    body.messages.first?.content.contains("Format the output as an email") == true)
                XCTAssertTrue(
                    body.messages.first?.content.contains("Use a businesslike, professional style.")
                        == true)
                XCTAssertTrue(
                    body.messages.first?.content.contains("Use a formal form of address.") == true)

                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                let data = Data(
                    #"{"choices":[{"message":{"content":"Polished remote text"}}]}"#.utf8)
                return (response, data)
            }

            let configuration = AIRemoteProviderConfiguration(
                id: "openrouter",
                preset: .openRouter,
                displayName: "OpenRouter",
                baseURLString: "https://openrouter.ai/api/v1",
                discoveredModels: [
                    AIRemoteModel(id: "openai/gpt-4o-mini", displayName: "GPT-4o Mini")
                ]
            )
            let credentials = TestRemoteProviderCredentialStore(apiKey: "test-key")
            let provider = OpenAICompatibleRemoteTextProcessor(
                configuration: configuration,
                credentialProvider: credentials,
                session: session)
            let model = try XCTUnwrap(provider.models().first)
            XCTAssertEqual(credentials.loadCount, 0)

            let result = try await provider.process(
                AIProcessingRequest(
                    text: "Ich geh morgen klettern.",
                    stage: .final,
                    locale: Locale(identifier: "de_DE"),
                    configuration: AIProcessingConfiguration(
                        enabled: true,
                        selectedModelID: model.id,
                        applyDuringLiveInsertion: true,
                        applyToFinalResult: true,
                        revisionGoal: .adaptFormat,
                        formattingMode: .email,
                        style: .business,
                        salutation: .formal,
                        toneAdjustmentEnabled: true,
                        salutationAdjustmentEnabled: true,
                        formatAdaptationEnabled: true
                    )
                ),
                model: model
            )

            XCTAssertEqual(result, "Polished remote text")
            XCTAssertEqual(credentials.loadCount, 1)
        }

        func testRemoteModelDecodingDefaultsToQuickSettingsEligible() throws {
            let data = Data(#"{"id":"local-model","displayName":"Local model"}"#.utf8)
            let model = try JSONDecoder().decode(AIRemoteModel.self, from: data)

            XCTAssertTrue(model.quickSettingsEligible)
        }

        func testOptionalAPIKeyProviderOmitsAuthorizationHeader() async throws {
            let session = makeSession()
            StubURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.absoluteString, "http://localhost:11434/v1/models")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                let data = Data(#"{"data":[{"id":"llama3.2","name":"Llama 3.2"}]}"#.utf8)
                return (response, data)
            }

            let models = try await OpenAICompatibleRemoteTextProcessor.discoverModels(
                configuration: AIRemoteProviderConfiguration.template(for: .ollama),
                apiKey: "",
                session: session
            )

            XCTAssertEqual(models, [AIRemoteModel(id: "llama3.2", displayName: "Llama 3.2")])
        }

        private func makeSession() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubURLProtocol.self]
            return URLSession(configuration: configuration)
        }
    }

    private final class StubURLProtocol: URLProtocol {
        typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
        private static let handler = Mutex<Handler?>(nil)
        static var requestHandler: Handler? {
            get { handler.withLock { $0 } }
            set { handler.withLock { $0 = newValue } }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.requestHandler else {
                fatalError("StubURLProtocol.requestHandler not set")
            }

            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private final class TestRemoteProviderCredentialStore: AIRemoteProviderCredentialProviding,
        @unchecked Sendable
    {
        private let apiKey: String
        private let lock = NSLock()
        private var storedLoadCount = 0

        var loadCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return storedLoadCount
        }

        func hasAPIKey(providerID: String) -> Bool {
            !apiKey.isEmpty
        }

        init(apiKey: String) {
            self.apiKey = apiKey
        }

        func loadAPIKey(providerID: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            storedLoadCount += 1
            return apiKey
        }
    }

    private struct RequestBody: Decodable {
        struct Message: Decodable {
            let role: String
            let content: String
        }

        let model: String
        let messages: [Message]
    }

    extension InputStream {
        fileprivate func readToEnd() -> Data? {
            open()
            defer { close() }

            let chunkSize = 4096
            var data = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { buffer.deallocate() }

            while hasBytesAvailable {
                let count = read(buffer, maxLength: chunkSize)
                if count < 0 {
                    return nil
                }
                if count == 0 {
                    break
                }
                data.append(buffer, count: count)
            }

            return data
        }
    }
#endif
