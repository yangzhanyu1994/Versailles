# Contratos: tipos compartilhados e protocolos

Versão 1, de 19/12/2026, com acréscimos datados. Este documento é a especificação dos tipos e protocolos.

Cada módulo implementa um protocolo daqui, no seu próprio diretório. Os contratos são estáveis: mudanças são aditivas e registradas aqui.

## 1. Princípios

- **Swift 6**, no modo de linguagem 6, com concorrência estrita.
- **Tipos públicos:**
  - Todos são `Sendable`.
  - Valores são `struct` ou `enum` com `Hashable`, e também `Codable` quando forem persistidos, trafegarem pelo MCP ou servirem de fixture.
- **Operações:**
  - Assíncronas: `async throws`.
  - Contínuas: `AsyncStream` ou `AsyncThrowingStream`.
  - Nada de callback, de `@MainActor` ou de singleton nos alvos portáteis.
- **Alvos portáteis** (`VersaillesCore`, `VersaillesProviders`, `VersaillesPlatform`, `VersaillesRuntime`, `VersaillesTestSupport` e `versailles-mcp`):
  - Importam só `Foundation`, mais `FoundationNetworking` com `#if canImport`.
  - Proibido: AppKit, CoreGraphics, ScreenCaptureKit, AVFoundation, Speech, Security, ApplicationServices, Cocoa, os e Combine.
  - O `scripts/check-portable.sh` falha o CI se aparecer um desses imports.
- **Sem dependências externas.** Uma dependência nova precisa de justificativa explícita.
- **Idioma:** código, identificadores e comentários em inglês; os documentos em `docs/` ficam em português.
- **Testes:** com o swift-testing (`import Testing`).
- **Segredos:**
  - Nunca são `String` solta, e sim o tipo `Secret`, cuja `description` é `<redacted>`.
  - Nenhum log imprime segredo nem corpo HTTP inteiro: o corpo é truncado em 300 caracteres e redigido.
- **Coordenadas:**
  - Em pontos globais de tela, com a origem no canto superior esquerdo da tela principal (a mesma convenção do AX e do CGEvent no macOS).
  - Quem converte coordenadas de imagem (pixels, ou 0–1 normalizado) para pontos é dono dessa conversão e precisa documentá-la.

## 2. Mapa de diretórios

| Diretório | Conteúdo |
|---|---|
| `Sources/VersaillesCore/Model/` | tipos do modelo |
| `Sources/VersaillesCore/Events/` | eventos |
| `Sources/VersaillesCore/Logging/` | log e redação |
| `Sources/VersaillesCore/Safety/` | política de segurança |
| `Sources/VersaillesCore/Journal/` | diário e undo |
| `Sources/VersaillesRuntime/Execution/` | `ActionExecutor` |
| `Sources/VersaillesCore/FastPath/` | camada local sem modelo |
| `Sources/VersaillesRuntime/Loop/` | coordenador do ciclo em tempo real (`ciclo.md`) |
| `Sources/VersaillesRuntime/Planner/` | prompt e parser em streaming |
| `Sources/VersaillesRuntime/Routing/` | roteador e especulação |
| `Sources/VersaillesRuntime/Voice/` | pipeline de voz, barge-in, TTS |
| `Sources/VersaillesRuntime/Observation/` | snapshot, diff, pré-busca |
| `Sources/VersaillesProviders/Contracts/` | contratos dos provedores |
| `Sources/VersaillesProviders/Decision/` | provedores de decisão |
| `Sources/VersaillesProviders/Generators/` | geradores de texto |
| `Sources/VersaillesProviders/Speech/` | STT e TTS em nuvem |
| `Sources/VersaillesPlatform/` | protocolos e `EnvironmentSecretStore` |
| `Sources/VersaillesTestSupport/` | fakes dos protocolos, em `Fakes/<Area>/` |
| `Sources/VersaillesMac/Screen/` e `Sources/VersaillesMac/Accessibility/` | tela e acessibilidade |
| `Sources/VersaillesMac/Input/` e `Sources/VersaillesMac/Apps/` | entrada e apps |
| `Sources/VersaillesMac/Audio/` e `Sources/VersaillesMac/Speech/` | áudio e fala |
| `Sources/VersaillesMac/System/` | Keychain, permissões, perfil de hardware |
| `Sources/VersaillesMac/Overlay/` e `Sources/VersaillesApp/` | overlay e app |

Os testes de cada área ficam em `Tests/<Alvo>Tests/<Area>/`.

> Decisão de 19/12/2026: o Core não depende do Platform. Por isso, a composição que usa os protocolos de plataforma (executor e ciclo) fica no alvo portátil `VersaillesRuntime`, acima de Core, Platform e Providers. Nada de protocolos espelhados no Core.

## 3. VersaillesCore, tipos do modelo (`Model/`)

Geometria, sem CGRect:
- `Point`: `x` e `y`, ambos `Double`.
- `Size`: `width` e `height`.
- `Rect`: `origin` e `size`, mais as derivadas `center`, `minX`, `maxX`, `minY`, `maxY`, `contains(_:)` e `intersection(_:)`.

Telas e apps:
- `DisplayID(rawValue: UInt32)`.
- `DisplayInfo`: `id`, `frame: Rect`, `scale: Double`, `isMain`.
- `AppRef`: `bundleID: String?`, `name: String`, `pid: Int32`.

Elementos de interface:
- `ElementID(rawValue: String)`: estável dentro de um `AccessibilitySnapshot`. O leitor mantém o mapa do ID para o handle vivo.
- `ElementRole`, um enum normalizado com `rawRole` preservado à parte: `button`, `link`, `textField`, `textArea`, `checkbox`, `radio`, `menuItem`, `menu`, `menuBar`, `tab`, `list`, `row`, `cell`, `image`, `staticText`, `window`, `group`, `toolbar`, `scrollArea`, `popUpButton`, `comboBox`, `slider`, `other`.
- `ScreenElement`:
  - `id`, `role`, `rawRole`, `subrole?`;
  - `title?`, `label?` (descrição de acessibilidade), `value?`, `placeholder?`, `help?`;
  - `frame: Rect?`, `isEnabled`, `isFocused`, `isSelected`;
  - `actions: [String]` (ex.: `AXPress`);
  - `parent: ElementID?`, `depth: Int`, `app: AppRef?`.
- `AccessibilitySnapshot`: `app: AppRef`, `windowTitle: String?`, `elements: [ScreenElement]`, `capturedAt: Date`, `truncated: Bool`, `focusedElement: ElementID?`, `pageFingerprint: UInt64?` (código do endereço da página web, para saber se é outra; o endereço não é guardado).

Mídia:
- `ImagePayload`: `data: Data`, `mimeType: String`, `pixelWidth: Int`, `pixelHeight: Int`.
- `AudioFormat`: `sampleRate: Double`, `channelCount: Int`, `encoding: .pcmFloat32 | .pcmInt16`.
- `AudioChunk`: `format`, `data: Data`, `hostTimeNanos: UInt64`.
- `AudioPayload`: `data: Data` e `mimeType: String`, para áudio inteiro (wav, mp3) como evidência.
- `ScreenFrame`:
  - `id: UInt64`, `display: DisplayID`, `capturedAt: Date`;
  - `frameInPoints: Rect`, `scale: Double`, `image: ImagePayload`;
  - `changeRatio: Double?` (0–1 em relação ao quadro anterior, quando o produtor calcula).

Entrada e ações:
- `MouseButton`: `left`, `right`, `middle`.
- `Modifier`: `command`, `option`, `control`, `shift`, `function`.
- `KeyCombo`: `key: String` (nome canônico: `"return"`, `"escape"`, `"tab"`, `"space"`, `"a"`, `"f5"`, `"left"` etc., documentado num enum de nomes válidos) e `modifiers: Set<Modifier>`. `init(key:modifiers:) throws` normaliza um nome conhecido e lança `VersaillesError.invalidInput` para nome desconhecido.
- `ActionTarget`: `.element(ElementID)`, `.point(Point)` ou `.focused`.
- `Action`, um enum `Codable`. Cada caso tem uma linha canônica de texto, para o planejador e o diário (ver 3.1):
  - `click(target, button, count)`
  - `moveMouse(to)`
  - `drag(from, to)`
  - `scroll(target, dx, dy)`, em pontos
  - `typeText(text, into: ActionTarget?)`
  - `press(KeyCombo)`
  - `openApplication(name)`, que aceita nome ou bundle ID
  - `openURL(URL)`
  - `activate(AppRef)`
  - `performElementAction(ElementID, name)`
  - `setValue(ElementID, value)`
  - `wait(milliseconds)`
- `RiskLevel`, `Comparable`: `none < low < medium < high < blocked`.
- `ActionStep`: `id: UUID`, `action`, `rationale: String?`, `risk: RiskLevel?`, `origin: .user | .planner | .fastPath | .untrusted`, `provenance: StepProvenance?`.
- `StepProvenance` (decisão de 20/12/2026): `referencedElementIDs: [ElementID]` ordenados por valor bruto e sem duplicatas, `textFromScreen: Bool`, `snapshotGeneration: UInt64`. Vale para **toda** origem: quem produz um passo a partir de um snapshot (planejador; roteador local/decision quando usa o snapshot) preenche a proveniência; `snapshotGeneration == 0` significa produtor sem consciência de geração. Em `ActionStep`, o campo é opcional com padrão `nil` no `init` e o `Codable` sintetizado aceita JSON antigo sem a chave `provenance`. O coordenador do ciclo valida o par `(ElementID, snapshotGeneration)` a partir de `step.provenance` **antes** de chamar o gate, e deriva dele a proveniência entregue ao `StepGateContext` (inclusive `textFromScreen`, sinal de possível injeção pela tela).
- `ActionOutcome`: `.success`, `.failed(reason)`, `.skipped(reason)` ou `.cancelled`.

Conversa e estado:
- `Transcript`: `id: UUID` (do enunciado), `text`, `isFinal`, `locale: String`, `confidence: Double?`, `startedAt: Date`, `updatedAt: Date`, `providerID: String`.
- `AgentState`: `idle`, `listening`, `thinking`, `acting`, `awaitingConfirmation`, `interrupted`, `error`. São os mesmos estados da pílula da interface.
- `InterruptSource`: `voice`, `text`, `escapeKey`, `userMouse`, `userKeyboard`, `ui`, `safety`.
- `ConfirmationRequest`: `id`, `summary: String`, `risk`, `step: ActionStep`, `expiresAt: Date`.
- `Permission`: `screenRecording`, `accessibility`, `microphone`, `speechRecognition`, `inputMonitoring`.
- `PermissionStatus`: `granted`, `denied`, `notDetermined`, `restricted`, `unknown`.
  - `granted`: a permissão está utilizável.
  - `denied`: a pessoa ou o sistema negou explicitamente, quando a API distingue essa recusa.
  - `notDetermined`: ainda não houve decisão/pergunta, quando a API distingue esse estado.
  - `restricted`: o acesso está bloqueado por política do sistema/perfil/gerenciamento.
  - `unknown`: a API não permite distinguir recusa de ausência de decisão, ou o estado futuro ainda não é mapeado. Nunca é tratado como concedido.
  - No macOS, `accessibility`, `screenRecording` e `inputMonitoring` usam APIs booleanas de preflight e, portanto, retornam apenas `granted` ou `unknown`; `microphone` e `speechRecognition` mapeiam `granted`, `denied`, `notDetermined` e `restricted` dos frameworks AVFoundation/Speech, reservando `unknown` para casos futuros desconhecidos. Os fakes usam esses mesmos padrões quando não há roteiro explícito.

Segredos:
- `Secret`: `init(_ value: String)` e `reveal() -> String`. A `description` e o `debugDescription` são `<redacted>`. Não é `Codable`.
- `SecretRef(name: String)`, por exemplo `"provider.jev.apiKey"`.

Erro:
- `VersaillesError: Error, Sendable`, com os casos:
  - `permissionDenied(Permission)`
  - `missingCapability(String)`
  - `providerUnavailable(String)`
  - `network(String)`
  - `http(status: Int, bodyPreview: String)`, com o preview já redigido
  - `decoding(String)`
  - `timeout`
  - `cancelled`
  - `unsupported(String)`
  - `invalidInput(String)`
  - `system(operation: String, code: Int32)`, para falhas de serviços do sistema operacional com `OSStatus`/código inteiro, como Keychain. `operation` é um rótulo estável e não sensível (por exemplo `keychain.write`); nunca inclui segredo, conteúdo de item, caminho de arquivo ou entrada da pessoa.
  - `elementNotFound(ElementID)`

### 3.1 Linha canônica de ação

Formato texto, uma ação por linha, à moda do Freefall:
- `click @e12`
- `click 640,380 right x2`
- `type "voos para Lisboa" @e7`
- `press cmd+t`
- `scroll @e3 0,-400`
- `open "Safari"`
- `open-url https://…`
- `wait 300`

`Action` precisa ter `init?(line:)`, `func validate() throws` e `var line: String { get throws }`, com ida e volta testada. O `Decodable` valida o mesmo domínio e falha com `DecodingError.dataCorrupted`; uma linha inválida devolve `nil` e uma serialização inválida lança `VersaillesError.invalidInput`, nunca derruba o processo. É o idioma em que o planejador escreve e em que o diário registra.

## 4. VersaillesCore, eventos e log (`Events/` e `Logging/`)

- `AgentEvent`:
  - `stateChanged(AgentState)`
  - `transcript(Transcript)`
  - `stepProposed(ActionStep)`
  - `stepFinished(ActionStep, ActionOutcome)`
  - `confirmationRequested(ConfirmationRequest)`
  - `interrupted(InterruptSource)`
  - `assistantSpeech(String)`
  - `failure(VersaillesError)`
- `EventBus`: um actor com `publish(_:)` e `subscribe() -> AsyncStream<AgentEvent>`. Vários assinantes; nenhum assinante lento bloqueia os outros (buffer com descarte das mais antigas).
- Log:
  - `LogLevel`: `debug`, `info`, `notice`, `warning`, `error`.
  - `protocol LogSink: Sendable { func log(_ level: LogLevel, category: String, _ message: String) }`.
  - Um `StderrLogSink` portátil.
  - O utilitário `Redactor.httpBodyPreview(_:limit:)`, que corta em 300 caracteres e mascara `Bearer …`, `key=…` e o padrão de chaves conhecidas.

## 5. VersaillesProviders, contratos (`Contracts/`)

Identificação:
- `ProviderID(rawValue: String)`, por exemplo `"jev"`, `"gemini-decision"`, `"openai-decisions"`, `"openrouter-decisions"`.
- `ProviderKind`: `decision`, `generator`, `speechToText`, `textToSpeech`.
- `Capability`, um enum `String`:
  - decisão: `decisionNoul`, `decisionChoice`, `decisionScore`, `decisionBox`;
  - entrada: `textInput`, `imageInput`, `audioInput`, `videoInput`, `pdfInput`;
  - geração: `textGeneration`, `streamingOutput`;
  - voz: `speechToText`, `streamingSpeechToText`, `textToSpeech`, `realtimeVoice`.
- `protocol Provider: Sendable`, com `id: ProviderID`, `kind: ProviderKind`, `displayName: String` e `capabilities: Set<Capability>`.

Decisão:
- `DecisionEvidence`: `.text(String)`, `.json(String)`, `.image(ImagePayload)`, `.audio(AudioPayload)`, `.video(data: Data, mimeType: String)`.
- `NamedEvidence`: `key: String` e `value: DecisionEvidence`. A ordem importa.
- `DecisionQuestion`: `instructions: String`, `criteria: String?` e `kind`, que pode ser:
  - `.noul`;
  - `.choice(options: [ChoiceOption], allowNone: Bool)`, onde `ChoiceOption` tem `key` e `label`, nessa ordem;
  - `.score`;
  - `.box(imageEvidenceKey: String)`.
- `DecisionRequest`: `evidence: [NamedEvidence]`, `questions: [String: DecisionQuestion]`, `modelOverride: String?`, `timeout: Duration?`.
- `DecisionAnswer`:
  - `.noul(Double)` com P(sim) entre 0 e 1;
  - `.choice(key: String?, scores: [String: Double])`, onde nil significa "nenhuma";
  - `.score(Double)`;
  - `.box(Rect, confidence: Double?)`, com o retângulo em coordenadas normalizadas 0–1 da imagem.
- `DecisionUsage`: `model: String`, `inputTokens: Int?`, `latency: Duration`, `estimatedCostUSD: Double?`.
- `DecisionResponse`: `answers: [String: DecisionAnswer]` e `usage: DecisionUsage`.
- `DecisionLimits`: `maxQuestions: Int`, `contextTokens: Int`.
- O protocolo `DecisionProvider: Provider` tem:
  - `var limits: DecisionLimits`;
  - `func decide(_ request: DecisionRequest) async throws -> DecisionResponse`;
  - `func warmUp() async`, que abre e mantém a conexão HTTP/2 quente.
- Regra de desenho, tirada das medições:
  - Uma chamada por turno, com as perguntas agrupadas.
  - O `state` define a semântica de todas as perguntas do grupo, então perguntas sobre assuntos diferentes vão em requisições separadas.

Geração de texto (o planejador escreve linhas canônicas e não usa tool calling na v1):
- `ContentPart`: `.text(String)` ou `.image(ImagePayload)`.
- `ChatMessage`: `role: .system | .user | .assistant` e `content: [ContentPart]`.
- `GenerationRequest`: `messages`, `modelOverride: String?`, `maxOutputTokens: Int?`, `temperature: Double?`, `reasoningEffort: String?`, `stopSequences: [String]`.
- `GenerationEvent`:
  - `.textDelta(String)`;
  - `.finished(GenerationUsage)`, onde `GenerationUsage` tem `model`, `inputTokens?`, `outputTokens?`, `timeToFirstToken: Duration?` e `total: Duration`.
- O protocolo `GeneratorProvider: Provider` tem `func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error>`. Cancelar a task que consome o stream cancela a requisição HTTP.

Voz:
- O protocolo `SpeechToTextSession: Sendable` tem:
  - `var transcripts: AsyncThrowingStream<Transcript, Error> { get }`, com parciais (`isFinal == false`) e finais;
  - `func append(_ chunk: AudioChunk) async throws`;
  - `func finishInput() async throws`;
  - `func cancel() async`.
- O protocolo `SpeechToTextProvider: Provider` tem:
  - `func supportedLocales() async -> [String]`;
  - `func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession`.
- `BackedSpeechToText` (`VersaillesRuntime`) é um `SpeechToTextProvider` feito de dois: o escolhido pela pessoa e um segundo, que ouve o mesmo som. As parciais são só do primeiro. O final do primeiro sai na hora quando `Rules.standsAlone` aceita; senão, espera o do segundo por até 300 ms, e `Rules.rescues` diz se ele toma o lugar. `cancel()` fecha os dois.
- `NameSoundScoring` (`VersaillesRuntime`) diz quanto o começo de uma frase soa como o nome, de 0 a 1: `load()`, `unload()` e `score(_:)`, com 24.000 amostras a 16 kHz e a fala começando na amostra 2.400. No Mac é o `SoundOfTheName`. As regras estão em `NameInTheSound`: a nota só diz que o nome foi dito, e quem decide que é chamada é o pedido. Uma chamada assim vem com `WakeActivation.isByTheSound`, sem `phrase`, e vale como fala de qualquer pessoa perto do microfone (`RequestSpeaker.anyone`).
- `SessionCoordinator.isAsking` (`VersaillesRuntime`) diz se o que for dito agora responde a algo: uma confirmação na tela ou a pergunta do modelo que encerrou o turno anterior, enquanto ela vale. `InvocationTurnCoordinating.isAsking` (`VersaillesMac`) repassa isso; o padrão é `false`.
- O protocolo `TextToSpeechProvider: Provider` tem `func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error>`.
- `IncrementalSpeechProvider: TextToSpeechProvider` aceita também `func synthesize(_ pieces: AsyncThrowingStream<String, Error>, voice: String?) -> AsyncThrowingStream<AudioChunk, Error>`. Cada trecho contém apenas texto novo. O fim da entrada encerra o envio e ainda permite receber o áudio restante. Cancelar a reprodução encerra a sessão. O adaptador Doubao usa PCM16 mono a 24 kHz e uma conexão WebSocket por resposta.
- `GrowingReply` envia frases completas do texto já filtrado, sem repetir o prefixo. Se a resposta mudar de prefixo, interrompe a leitura. Respostas sobre a tela e resultados de ações aguardam o texto final.
- MiniCPM-o 5.5 (24/12/2026): cliente WebSocket FC duplex em `VersaillesProviders`. URL `wss://api.modelbest.cn/v1/realtime?model=MiniCPM-o-5.5&mode=omni|audio`, cabeçalho `Authorization: Bearer`. `session.init` leva `fc_duplex: true`, `system.segments`, `system.tools`, `generate_audio` e, em omni, `max_slice_nums`. A entrada é `input.append` com `audio_base64` (1 s, 16 kHz, float32) e, em omni, exatamente um JPEG. A saída falada é PCM float32 a 24 kHz. `input.tool_result` e `input.standalone_event` voltam no Unit seguinte. A sessão em primeiro plano está em `MiniCPMRealtimeSession` (Runtime): barge-in corta a reprodução local depois de cerca de 250 ms de voz seguida, para um estalo do alto-falante não picar a fala; com `generate_audio`, nenhum TTS local fala a mesma resposta. A chave fica no `SecretStore` em `provider.minicpm-realtime.apiKey`. As ações de desktop passam pelo coordenador e pelo SafetyGate.

Configuração e registro:
- `ProviderConfig`, `Codable`, com:
  - `id: ProviderID`, `kind`, `vendor: String`;
  - `baseURL: URL?`, `model: String`;
  - `secret: SecretRef?`;
  - `priority: Int`, `enabled: Bool`, `options: [String: String]`.
- `ProviderRegistry` (actor):
  - `register(_ provider: any Provider, priority: Int)`;
  - `func decisionProvider(requiring: Set<Capability>) -> (any DecisionProvider)?`;
  - e o equivalente para `generator`, `speechToText` e `textToSpeech`;
  - `func all() -> [ProviderDescriptor]`.
- Política de roteamento do registro:
  - Escolhe o provedor habilitado de maior prioridade que tenha todas as capacidades pedidas.
  - Se nenhum tiver, devolve nil. Quem chama degrada com elegância: a decisão acelera, nunca bloqueia.
- `HTTPTransport`, para testar sem rede:
  - O protocolo `protocol HTTPTransport: Sendable { func send(_ request: HTTPRequest) async throws -> HTTPResponse }` e os tipos `HTTPRequest` e `HTTPResponse` portáteis.
  - `HTTPRequest` é `Codable` para fixtures e diagnóstico estruturado, mas a codificação é intencionalmente com perda de sigilo: cabeçalhos sensíveis (`Authorization`, `x-api-key`, `x-goog-api-key`, `Cookie`, `Proxy-Authorization` e nomes que contenham os mesmos fragmentos de credencial já usados pela redação) são escritos como `<redacted>`; valores de outros cabeçalhos ainda passam pelo `Redactor`. O corpo é preservado para permitir fixtures, então a forma codificada não é automaticamente segura para log quando o corpo contém dados da pessoa. O transporte real usa o valor em memória, não uma cópia decodificada; portanto uma requisição decodificada com `<redacted>` não deve ser reenviada.
  - `URLSessionTransport`, com uma única `URLSession` reaproveitada e HTTP/2.
  - Um método de streaming, `func stream(_:) -> AsyncThrowingStream<Data, Error>`, para SSE.

## 6. VersaillesPlatform, protocolos

- `PermissionsProvider`:
  - `status(_ p: Permission) async -> PermissionStatus`;
  - `request(_:) async -> PermissionStatus`;
  - `openSystemSettings(for:) async`.
- `ScreenSource`:
  - `displays() async throws -> [DisplayInfo]`;
  - `capture(_ config: CaptureConfiguration) async throws -> ScreenFrame`;
  - `frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error>`, com o portão de mudança: só emite quando `changeRatio` passa do limiar;
  - `setActivity(_ level: CaptureActivity) async`, com `.idle` (fps mínimo: o stream continua vivo a cerca de 0,2 fps e não pausa; quem quer zero trabalho chama `stop()`) e `.active` (fps alto, por exemplo 12).
  - `CaptureConfiguration`: `display: DisplayID?`, `maxDimension: Int`, `format: .jpeg(quality) | .png`, `idleFPS`, `activeFPS`, `changeThreshold`, `excludeOwnWindows: Bool`, `showsCursor: Bool`.
- `AccessibilityReader` (ler e agir via AX, com um único dono na plataforma porque compartilha o cache de handles):
  - `frontmostApplication() async throws -> AppRef?`;
  - `frontmostResolution() async throws -> FrontmostResolution` (aditivo, 19/12/2026), com `.external(AppRef)`, `.ownProcess(AppRef)` e `.unknown`. Há uma implementação padrão no protocolo, que traduz `nil` de `frontmostApplication()` como `.unknown`;
  - `snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot`;
  - `element(at: Point) async throws -> ScreenElement?`;
  - `element(at: Point, in app: AppRef) async throws -> ScreenElement?` (aditivo, 19/12/2026): hit test endereçado só a `app`. Quem conhece o app alvo deve preferir esta forma. A implementação padrão filtra o resultado de `element(at:)` pelo dono;
  - `pin(_ approved: ScreenElement) async throws -> ScreenElement` (20/12/2026): prende um elemento já aprovado ao seu handle vivo, sem reler a árvore. Aceita também o elemento devolvido por um `pin` anterior: confere o mesmo handle e mantém o id;
  - `pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement` (aditivo, 20/12/2026): o mesmo, e confere que um clique em `point` ainda chega nesse elemento. Se outro estiver na frente, lança `ApprovedElementError.covered`. A implementação padrão combina `pin` com `element(at:)`. No leitor do Mac, “outro na frente” inclui a janela de outro app que a lista de janelas põe primeiro no ponto, fora as nossas, a barra de menus e a camada transparente do Dock (20/12/2026);
  - `perform(_ actionName: String, on: ElementID) async throws`. Depois de enviada a ação, só “ação não suportada” é recusa do app (`VersaillesError.invalidInput`). Sem resposta a tempo é `VersaillesError.timeout`. Qualquer outro erro, como “elemento inválido” ou a falha genérica, lança `AccessibilityActionError.unconfirmed(id, action:)`: a ação pode ter acontecido. Erros antes do envio seguem como antes. No leitor do Mac, a ação espera até 400 ms, e as leituras continuam com 80 ms (20/12/2026);
  - `setValue(_ value: String, on: ElementID) async throws`;
  - `focus(_ element: ElementID) async throws`;
  - `changes(for app: AppRef?) -> AsyncStream<AccessibilityChange>`.
  - `AccessibilityQuery`: `app: AppRef?` (nil = frente), `maxElements`, `maxDepth`, `interactiveOnly: Bool`, `includeOffscreen: Bool`, `roles: Set<ElementRole>?`. O elemento com o foco do teclado vem sempre no snapshot, mesmo fora dos filtros e limites, menos com `maxElements` 0 (20/12/2026).
  - **Agir só sobre o elemento aprovado.** Um `ElementID` é só a ordem de leitura de um snapshot e pode nomear outro controle na leitura seguinte. Por isso:
    - `pin` relê só aquele elemento e o compara com o aprovado (`ElementIdentity`: papel, subpapel, título, rótulo, aplicativo, posição e tamanho aproximados; `placeholder` e `help` quando não há título nem rótulo; e o valor, em textos sem nome). `ElementIdentity.mismatch(approved:live:approvedValueIsRedacted:)` aceita um valor aprovado que o observador ocultou. Se o elemento sumiu ou mudou, lança `ApprovedElementError.vanished` ou `.changed`, e nada é enviado à tela;
    - o elemento devolvido traz os atributos atuais e um id que vale para aquele handle em `perform`, `setValue` e `focus`, mesmo que um snapshot posterior reaproveite o id aprovado;
    - a implementação padrão do protocolo recusa com `VersaillesError.unsupported`;
    - no `VersaillesRuntime`, `StepExecutor.executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult` recebe o mesmo elemento que o gate avaliou: o referenciado ou, para entrada de teclado, o focado. Um passo que referencia um elemento sem trazê-lo é recusado. Com `targetChanged == true` no resultado, o coordenador observa e decide de novo, no máximo uma vez;
    - `StepExecutor.executeStep(_:approvedTarget:approvedDropTarget:approvedApplication:)` (aditivo, 20/12/2026) traz também o elemento no destino de um arraste e o app que estava na frente quando o gate avaliou o passo. A implementação padrão chama a forma curta;
    - **teclado:** digitar, colar (Cmd+V) e apertar teclas sem Cmd nem Ctrl exigem um elemento aprovado com foco. Os demais atalhos com Cmd ou Ctrl exigem só que o app da frente seja o aprovado; com foco desconhecido, continuam com risco alto e pedem confirmação. A última conferência antes de cada tecla, ou grupo de teclas, é que o app do elemento aprovado continua na frente; se outro app veio para a frente, o passo para ali, sem trazê-lo de volta e sem repetir o que já foi enviado (20/12/2026). Quebra de linha e Tab saem como teclas próprias (Return e Tab), e o foco é conferido antes do trecho seguinte. Num texto multilinha, como uma nota, o Tab vira texto e o foco fica. Os outros caracteres de controle (U+0000 a U+001F e U+007F) são recusados em `typeText`, pelo gate (`SafetyReason.controlCharacter`, bloqueio absoluto) e pelo executor, e nada é digitado (20/12/2026);
    - **clique por acessibilidade:** um `AXPress` que expira, ou que recebe `AccessibilityActionError.unconfirmed`, não vira clique físico. O passo falha com `effectApplied == true` e a nova leitura da tela decide. O clique físico só substitui um `AXPress` que o app recusou (“ação não suportada”) ou que falhou antes do envio (decisão de 20/12/2026). O mesmo vale para `performElementAction`, que nunca repete a ação (20/12/2026);
    - **recusa antes da pergunta:** o que já se sabe que será recusado é recusado antes de pedir confirmação, com mensagem em português.
  - **O próprio processo (issue #5).** Nenhuma implementação envia pedido AX ao processo do Versailles. Um pedido ao próprio pid é atendido dentro do processo, na thread de quem chama, e levou o AppKit e o SwiftUI para fora da main no travamento do “Teste final”. Para o próprio processo, o contrato é:
    - `frontmostApplication()` devolve `nil`, e `frontmostResolution()` devolve `.ownProcess`. Assim, `nil` continua compatível, mas quem precisa distinguir “sou eu” de “desconhecido” usa `frontmostResolution()`. É o caso do `ScreenObserver`, que alimenta o `focusedApp` do gate;
    - `snapshot` com o próprio app, explícito ou resolvido pela frente, devolve um snapshot **vazio** do próprio app (`elements == []`, `focusedElement == nil`), sem exigir permissão, e descarta os handles anteriores;
    - `element(at:)`, sem alvo, é *fail-closed*: se **qualquer** janela própria visível contém o ponto, devolve uma superfície própria sintética, sem AX. A ordem z e a camada não importam. Essa superfície tem `rawRole == "AXWindow"`, `app` igual ao próprio app, `isEnabled == false` e nenhum handle, então ações nela dão `elementNotFound`. O hit test global só roda quando nenhuma janela própria contém o ponto;
    - `element(at:in:)` com o próprio app devolve a mesma superfície sintética, sem AX. Com um app externo, o pedido vai só para aquele pid;
    - `element(at:in:)` responde qual é o elemento **daquele app** no ponto, e não o que um clique ali atingiria. Uma janela nossa por cima do ponto não aparece nessa resposta. Quem valida um clique por coordenada precisa, além disso, do fato “há UI própria no ponto”, que o leitor não informa;
    - `perform`, `setValue` e `focus` num handle do próprio processo dão `VersaillesError.unsupported`;
    - `changes(for: próprio)` termina na hora, e o stream de todos os apps nunca observa o próprio pid.
- `InputDriver`:
  - `execute(_ primitive: InputPrimitive) async throws`, onde `InputPrimitive` é um de: `moveMouse(to)`, `mouseDown(button, at)`, `mouseUp(button, at)`, `click(button, at, count)`, `scroll(at, dx, dy)`, `press(KeyCombo)`, `typeText(String)`.
  - `var userActivity: AsyncStream<UserInputEvent> { get }`, só com o input real da pessoa; os eventos injetados pelo agente são marcados e filtrados. `UserInputEvent`: `escapePressed(Date)`, `mouseMoved`, `mouseClicked`, `keyPressed`.
  - Requisito: Esc duas vezes em 1 s é visto por quem consome o stream, e o executor para tudo.
- `ApplicationController`:
  - `open(application: String) async throws -> AppRef`;
  - `open(url: URL) async throws`;
  - `activate(_ app: AppRef) async throws`;
  - `runningApplications() async throws -> [AppRef]`.
- `AudioInput`:
  - `start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>`;
  - `stop() async`;
  - `var level: AsyncStream<Float> { get }`, em RMS de 0 a 1, para a animação "ouvindo".
  - `AudioInputConfiguration`: `format: AudioFormat?` e `voiceProcessing: Bool`, que liga o AEC.
- `AudioOutput`:
  - `play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws`;
  - `stop() async`;
  - `var isPlaying: Bool { get async }`.
- `Overlay`:
  - `show(state: AgentState, detail: String?) async`;
  - `highlight(_ rect: Rect, style: HighlightStyle) async`;
  - `showPointerIntent(at: Point) async`;
  - `requestConfirmation(_ request: ConfirmationRequest) async -> Bool`, que devolve false quando expira;
  - `hide() async`.
- `SecretStore`:
  - `secret(for ref: SecretRef) async throws -> Secret?`;
  - `setSecret(_ secret: Secret, for ref: SecretRef) async throws`;
  - `removeSecret(for ref: SecretRef) async throws`.
  - Implementação portável incluída: `EnvironmentSecretStore`, com o mapa de `SecretRef` para variável de ambiente (`provider.jev.apiKey` → `VERSAILLES_TYPESAFE_API_KEY`, `provider.gemini.apiKey` → `VERSAILLES_GEMINI_API_KEY`, `provider.openrouter.apiKey` → `VERSAILLES_OPENROUTER_API_KEY`, `provider.quebragalho.apiKey` e `provider.quebragalho-anthropic.apiKey` → `VERSAILLES_QUEBRAGALHO_API_KEY`, `provider.opencode.apiKey` → `VERSAILLES_OPENCODE_API_KEY`, `provider.openai.apiKey` → `OPENAI_API_KEY`, `provider.anthropic.apiKey` → `ANTHROPIC_API_KEY`). Os quatro nomes antigos de TypeSafe, Gemini, OpenRouter e QuebraGalho sem prefixo não são lidos. Escrever nele lança `unsupported`.
- `HardwareProfileProvider`:
  - `current() async -> HardwareInfo`.
  - `HardwareInfo`: `chip: String`, `architecture: String`, `physicalMemoryBytes: UInt64`, `performanceCores: Int?`, `efficiencyCores: Int?`, `hasNeuralEngine: Bool`, `osName: String`, `osVersion: OperatingSystemVersion` ou equivalente portátil.

### 6.1 Memória curta da conversa (23/12/2026)

- `RecentConversation` (Runtime): as 3 últimas trocas, só na memória, por até 2 minutos depois da última. Acaba quando o app fecha, a tela é bloqueada ou o chamado por voz é desligado. Vai junto do `RecentRequest`, que continua com a regra dele (repetir uma ação, 10 segundos).
- `RoutingContext.earlier` e `RouterSessionContext.earlier`: essas trocas, para o planejador. O pedido ao modelo ganha um bloco `<earlier>` próprio, antes de `<user>` e depois do texto fixo. Sem troca recente, ou quando o pedido diz tudo por si ("abre a pasta de downloads"), ele é o mesmo de antes, byte a byte.
- Uma pergunta que se apoia na anterior ("e qual é a moeda de lá?") nunca vira busca só com as palavras soltas (`UncertainAnswer.searchPage(for:after:)`). A busca junta as palavras da pessoa nas duas perguntas, nunca as da resposta nem as da tela, com as mesmas recusas de antes. Sem uma pergunta anterior que diga o assunto, não há busca de reserva.
- Nada disso autoriza nada: a trava de segurança e a confirmação só leem o pedido de agora.

## 7. VersaillesTestSupport

Um alvo portátil, só usado pelos testes, com um fake de cada protocolo:
- `FakeScreenSource`, que emite quadros roteirizados.
- `FakeAccessibilityReader`, que carrega snapshots de fixture JSON e registra as ações recebidas.
- `FakeInputDriver`, que registra os primitivos e simula eventos do usuário.
- `FakeApplicationController`.
- `FakeAudioInput`, que lê um wav da fixture.
- `FakeAudioOutput`.
- `FakeOverlay`, que registra estados e responde às confirmações de forma roteirizada.
- `InMemorySecretStore`.
- `FakeHardwareProfile`.
- `FakeDecisionProvider` e `FakeGeneratorProvider`, roteirizados por regras, com latência simulada configurável.
- `FakeSpeechToText`, que emite parciais e finais roteirizados.
- `MockHTTPTransport`, que responde por URL e corpo e registra as requisições.

As fixtures ficam em `Tests/Fixtures/`. Inclua pelo menos um snapshot AX realista: uma janela do Mail com cerca de 40 elementos.

## 8. Package.swift e CI

- `VersaillesTestSupport` (portátil) depende de Core, Providers e Platform.
- `VersaillesRuntime` (portátil), exportado como library, depende de Core, Platform e Providers e recebe a composição de alto nível.
- Alvos de teste portáteis: `VersaillesCoreTests`, `VersaillesProvidersTests`, `VersaillesPlatformTests` e `VersaillesRuntimeTests`; `VersaillesMacTests` só no macOS.
- `scripts/check-portable.sh` procura os imports proibidos nos alvos portáteis e sai com erro.
- CI: build e testes no macOS; no Linux, só os alvos portáteis; o `check-portable.sh` roda nos dois.

## 9. Critérios de qualidade dos contratos

1. `swift build` e `swift test` passam, e o CI fica verde no macOS e no Linux.
2. Nenhum import proibido nos portáteis.
3. Zero avisos de concorrência no modo Swift 6.
4. Cada protocolo tem um fake no TestSupport e pelo menos um teste que o exercita.
5. Testes de ida e volta: `Action` ↔ linha canônica (pelo menos 25 casos, inclusive aspas e unicode em pt-BR); `Codable` dos tipos do modelo; política de roteamento do `ProviderRegistry`; redação do `Secret` e do `Redactor`.
6. Comentário de documentação curto em cada tipo e protocolo público.

## 10. Acréscimos

- `ItemRequest` e `ScreenIntent.item(ItemRequest)` (Core): uma ação sobre um item da tela, resolvida por quem tem a tela. Ver [`fastpath.md`](fastpath.md) §3.8.
- `RoutingContext.pointer` e `RouterSessionContext.pointer` (Runtime): onde está o mouse, em pontos globais. Só é lido num pedido sobre um item; nos outros é `nil`.
- `ConfirmationQuestion.text(for:named:isPerson:opens:)` (Core): a pergunta sobre um item, com o autor e o texto. Muda só as palavras; quem decide se pergunta é o SafetyGate.
- `ActionStep.opensAReply` (Core): o clique só abre onde se escreve o comentário. O roteador marca, e a trava desmarca se a tela mostra um diálogo ou um texto escrito num campo. Nunca é decodificado.
- `ActionStep.finishesWhatWasApproved` (Core): o passo termina o mesmo ato a que a pessoa acabou de dizer sim (o "Repostar" do menu). O ciclo marca. Nunca é decodificado.
- `ItemRequest.lacksText` e `ItemRequest.isGuess` (Core): comentário sem texto, e verbo que só vale se a tela confirmar.
- `SpokenName.written(in:)` (Core): o nome do app como se escreve, num texto ditado para outras pessoas.
- `ItemAnswer` (Core): o que foi dito em resposta a "Qual: …?". Diz qual item, nunca o que fazer. `loosely` é um nome sem marca de dono ou "esse" sozinho.
- `InvocationTurnCoordinating.dropWhichOne()` (Mac): "para" numa conversa sem nada rodando. A pergunta deixa de esperar.
- `ItemQuestion` (Runtime): a pergunta em aberto e o pedido dela. `RecentRequest.question(now:)` devolve a que ainda vale, e `isAnswered(by:)` diz se uma fala do microfone aberto a responde.
- `RecentRequest.forgetLine()` (Runtime): a janela aberta acabou sozinha. Esquece só a última ação. `forget()`, quando a pessoa encerra a conversa, esquece também a pergunta.
- `HeardVoice.isForTheAssistant(…question:)` e `isForTheConversation(…question:)` (Mac): a pergunta em aberto, se houver.
- `RequestSpeaker.lessTrusted(_:)` (Core): quem conta quando um pede e outro responde, a "Qual: …?" ou a uma pergunta do modelo (`SessionCoordinator.OpenQuestion.speaker`), na ordem `person`, `caller`, `anyone`, `loudspeaker`.
- `ElementRole.isPressed` e `ScreenElement.isPressable` (Core): o que um clique aciona, mesmo que o app não ofereça `AXPress`.
- `WakeController.callBegan` (Mac): uma vez por chamada mostrada, antes do primeiro `callHeard`. Serve para adiantar o que o pedido vai precisar.
- `AXAccessibilityReader.prepareApplicationInFront()` (Mac): liga a árvore do app da frente antes da primeira leitura. Não lê nada.
