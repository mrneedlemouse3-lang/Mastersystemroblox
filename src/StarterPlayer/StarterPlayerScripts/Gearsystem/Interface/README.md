# Gearsystem Interface

A camada Interface é executada no cliente. Ela apresenta o frame de vídeo e encaminha ações do jogador; não deve ser responsável por rodar a emulação autoritativa.

## FrameSurface.lua

FrameSurface converte o frame lógico Mode 4 de 256×192 pixels (cada pixel é um índice 0–31 de CRAM) para RGBA e o apresenta em um EditableImage.

Exemplo de construção no cliente:

    local AssetService = game:GetService("AssetService")
    local surface, reason = FrameSurface.new({
        assetService = AssetService,
        imageLabels = { internalTVImageLabel, exteriorScreenImageLabel },
    })
    assert(surface, reason)

    local frame = machine.vdp:renderFrame()
    assert(surface:update(frame, machine.vdp))

Passe a mesma instância EditableImage para a TV interna e o telão externo através de imageLabels; a superfície cria um único buffer RGBA reutilizável, escreve um inteiro little-endian de 32 bits por pixel e faz uma única chamada WritePixelsBuffer por frame. Isso evita criar duas imagens mutáveis ou tentar atualizá-las separadamente no mesmo frame. Depois de encerrar a sessão, chame surface:destroy() para restaurar os conteúdos anteriores e liberar a imagem.

O código usa AssetService:CreateEditableImage({Size = Vector2.new(256, 192)}), Content.fromObject(image), buffer.create/writeu32 (little-endian RGBA) e EditableImage:WritePixelsBuffer. O AssetService pode devolver nil se o orçamento editável do dispositivo estiver esgotado. EditableImage possui limites de memória no cliente; o uso requer habilitar Mesh/Image APIs nas configurações de segurança da experiência. A Engine documenta limite de uma EditableImage atualizada por frame no display side; compartilhar a imagem entre os dois ImageLabels é intencional. Esses requisitos precisam ser confirmados no Roblox Studio e em dispositivos de baixo desempenho antes de afirmar suporte de produção. Referências oficiais: https://create.roblox.com/docs/reference/engine/classes/EditableImage e https://create.roblox.com/docs/reference/engine/libraries/buffer.

FrameSurface não assume nem cria TVs, SurfaceGuis ou modelos de casa; o bootstrap da experiência injeta os ImageLabels corretos. Os testes automatizados usam doubles para buffer e AssetService, validando conversão e ciclo de vida, mas não substituem execução na Engine Roblox.

## EmulationRunner.lua

EmulationRunner coordena uma instância Machine local no cliente e publica a saída pela FrameSurface injetada. O módulo não cria nem escolhe a ROM, não resolve a casa do jogador e não decide os papéis P1/P2; essas decisões pertencem à camada World e ao bootstrap da experiência.

    local runner = EmulationRunner.new({
        machine = machine,
        surface = frameSurface,
        runService = game:GetService("RunService"),
        onAudioSamples = function(samples)
            audioAdapter:writeMonoSamples(samples)
        end,
    })
    assert(runner:start())

O agendador usa RunService.PreRender e calcula o clock padrão de CPU em 3.579.545 Hz (NTSC) ou 3.546.893 Hz (PAL). A duração do frame vem de VDP:getTStatesPerScanline() × VDP:getScanlinesPerFrame(). O delta real entre frames é convertido em T-states; frações são acumuladas e os ciclos excedentes da última instrução ficam como dívida para a atualização seguinte. O limite maxCatchUpFrames restringe a recuperação depois de travamentos; ciclos e frames descartados ficam visíveis em getSnapshot().

Um frame é apresentado apenas quando o contador do VDP muda. As amostras PCM são drenadas a cada avanço; onAudioSamples é opcional e recebe uma lista mono quando há dados. Sem adaptador de áudio, as amostras são descartadas em vez de permanecerem no buffer circular. A saída de áudio ainda depende de um adaptador compatível com as APIs Roblox e de validação no Studio/dispositivos.

Chame stop() para pausar, start() para retomar, e destroy() ao encerrar. Por padrão o runner não destrói a superfície; use ownsSurface = true somente quando ele for o proprietário exclusivo dela.

PreRender é um evento client-side e deve ser conectado por um LocalScript ou por um ModuleScript exigido por um LocalScript. RenderStepped é mantido apenas como fallback. O agendador é síncrono e executa Machine:runFor() durante PreRender; o custo em CPU, o frame pacing e a experiência em dispositivos móveis precisam de profiling no Roblox Studio antes de qualquer declaração de desempenho de produção. Referências oficiais: https://create.roblox.com/docs/reference/engine/classes/RunService e https://create.roblox.com/docs/reference/engine/classes/EditableImage.

## SessionInputRouter.lua

SessionInputRouter traduz o contrato de SessionService.SessionUpdate para chamadas Machine:setControllerButton(). Ele recebe os snapshots do servidor e aplica os estados P1/P2 ao emulador local, incluindo entrada inicial, entrada de P2, promoção de P2 para P1 e encerramento da sessão.

    local inputRouter = SessionInputRouter.new({
        machine = machine,
        houseId = houseId,
    })

    sessionRemotes.SessionUpdate.OnClientEvent:Connect(function(
        updatedHouseId,
        eventData,
        snapshot
    )
        inputRouter:applyUpdate(updatedHouseId, eventData, snapshot)
    end)

Inscreva o listener antes de solicitar WatchHouse/StartSession para não perder o primeiro snapshot. O adaptador verifica casa, sessão, slot, inputEpoch, sequência monotônica e revisão da sessão; cada entrada aceita vem acompanhada de um snapshot completo versionado, que é aplicado como estado canônico. Um evento atrasado com revisão anterior é rejeitado e não pode sobrescrever o estado de controle mais recente. Uma promoção preserva a sequência associada à mesma geração de entrada, embora a porta física mude de P2 para P1. Eventos de sessão encerrada liberam todos os botões. A chamada SubmitInput continua sendo responsabilidade do controlador de UI/input local; o router só consome a retransmissão validada pelo servidor.

O módulo não carrega ROMs, não cria uma Machine e não sincroniza o instante de início, o ciclo de CPU ou o estado interno do console entre espectadores tardios. Para multiplayer determinístico completo ainda são necessários um bootstrap client/server, início de emulação coordenado, distribuição licenciada da ROM e um protocolo de sincronização/replay ou savestate. A suíte usa uma Machine simulada, não RemoteEvents reais.

O sender mantém separado o estado confirmado pelo servidor e as transições locais ainda pendentes. Snapshots incorporam sequências aceitas e removem apenas comandos confirmados; RequestResult de rejeição usa {reason, inputEpoch, sequence} para descartar somente a transição correspondente. Assim uma rejeição atrasada não cancela botões posteriores independentes. A suíte cobre entradas sobrepostas, eco do servidor enquanto outra entrada está pendente e reconciliação por rejeição identificada.

## SessionInputBindings.lua

SessionInputBindings liga uma instância ativa de SessionInputSender ao ContextActionService local. O adaptador não determina papel, casa ou autorização; só deve ser criado para o jogador que controla aquela casa e destruído ao deixar a vaga.

    local keyMap = {
        Up = { Enum.KeyCode.W, Enum.KeyCode.Up, Enum.KeyCode.DPadUp },
        Down = { Enum.KeyCode.S, Enum.KeyCode.Down, Enum.KeyCode.DPadDown },
        Left = { Enum.KeyCode.A, Enum.KeyCode.Left, Enum.KeyCode.DPadLeft },
        Right = { Enum.KeyCode.D, Enum.KeyCode.Right, Enum.KeyCode.DPadRight },
        Button1 = { Enum.KeyCode.Z, Enum.KeyCode.ButtonA },
        Button2 = { Enum.KeyCode.X, Enum.KeyCode.ButtonB },
    }

    local bindings = SessionInputBindings.new({
        contextActionService = game:GetService("ContextActionService"),
        sender = inputSender,
        keyMap = keyMap,
        actionNamePrefix = "House_" .. houseId,
        createTouchButtons = true,
        touchButtonOptions = {
            Up = { title = "↑", position = UDim2.fromScale(0.18, 0.72) },
            Down = { title = "↓", position = UDim2.fromScale(0.18, 0.88) },
            Left = { title = "←", position = UDim2.fromScale(0.10, 0.80) },
            Right = { title = "→", position = UDim2.fromScale(0.26, 0.80) },
            Button1 = { title = "I", position = UDim2.fromScale(0.84, 0.78) },
            Button2 = { title = "II", position = UDim2.fromScale(0.92, 0.70) },
        },
        inputStates = {
            Begin = Enum.UserInputState.Begin,
            End = Enum.UserInputState.End,
            Cancel = Enum.UserInputState.Cancel,
            UnknownKeyCode = Enum.KeyCode.Unknown,
            Sink = Enum.ContextActionResult.Sink,
        },
    })
    assert(bindings:bind())

Forneça ao mapa pelo menos uma tecla/dispositivo por botão; é possível incluir várias teclas, setas e gamepads no mesmo controle. O módulo acompanha cada entrada pelo KeyCode e usa TouchId quando KeyCode é Unknown, de modo que soltar W não libera a direção enquanto a seta para cima continuar pressionada e toques distintos não se confundam. Com createTouchButtons = true, o ContextActionService cria controles móveis; touchButtonOptions aceita title e position (um UDim2) por botão. Ajuste keyMap e posições/títulos conforme o layout real de controles da experiência.

Se uma tecla ficar pressionada enquanto o sender está inativo, o estado físico é guardado sem enviar entrada. Depois de aplicar um snapshot que torne o jogador P1/P2, chame bindings:refresh() para reconciliar teclas que continuam pressionadas. Não chame refresh após uma rejeição de proximidade: isso poderia reenviar imediatamente um comando que acabou de ser recusado. Chame destroy() ao sair da sessão; ele tenta liberar os botões ativos e remove todas as ações do ContextActionService.

Quando createTouchButtons estiver ativo, também forneça UnknownKeyCode = Enum.KeyCode.Unknown; sem esse sentinel o construtor falha em vez de tratar todos os toques como uma única tecla indistinta. O ownership é atribuído apenas quando o sender muda realmente o estado, para que destroy() não solte um botão pressionado por outro componente.

O módulo recebe os estados Begin/End/Cancel e o resultado Sink por injeção, permitindo testes sem Enum/Engine Roblox. A suíte usa doubles do ContextActionService e SessionInputSender; o posicionamento, aparência e comportamento efetivo dos botões móveis precisam ser validados no Studio em tela pequena e dispositivos com gamepad.

## SessionInputClientBridge.lua

SessionInputClientBridge conecta os dois RemoteEvents de cliente aos três adaptadores anteriores. Construa Machine, SessionInputRouter, SessionInputSender e SessionInputBindings na camada da experiência; então injete-os no bridge:

    local bridge = SessionInputClientBridge.new({
        houseId = houseId,
        sessionUpdateRemote = sessionRemotes.SessionUpdate,
        requestResultRemote = sessionRemotes.RequestResult,
        replaySnapshotRemote = sessionRemotes.GetReplaySnapshot,
        leaveSessionRemote = sessionRemotes.LeaveSession,
        sender = inputSender,
        router = inputRouter,
        bindings = inputBindings,
        onRequestResult = function(operation, succeeded, value)
            -- Atualize aqui a UI de start/watch/join/leave.
        end,
    })
    assert(bridge:start())

Chame start() antes de enviar StartSession, WatchHouse ou JoinPlayer2, para que o cliente não perca o snapshot inicial. O bridge filtra atualizações de outras casas, aplica SessionUpdate primeiro ao router (Machine) e depois ao sender, e encaminha RequestResult de input à reconciliação de sequências/rejeições. Resultados de outras operações são passados a onRequestResult. Ao entrar em uma vaga ou receber nova inputEpoch, chama bindings:refresh() para reconciliar teclas que continuam pressionadas; eventos comuns não reabrem controles.

requestReplaySnapshot() chama GetReplaySnapshot:InvokeServer(houseId), se esse RemoteFunction opcional foi configurado. O servidor valida novamente casa, acesso e papel de sessão, aplica cooldown de 2 segundos por jogador por padrão e devolve apenas o histórico limitado daquela sessão. historyComplete indica se o início permanece retido; false significa que o prefixo inicial foi removido e replay integral desde power-on não é possível com esse histórico.

suspendUpdates()/resumeUpdates() pausam a aplicação de SessionUpdate durante reconstrução de replay. Enquanto suspenso, o bridge retém os eventos numa fila FIFO limitada por maxDeferredUpdates (padrão 512); estouro retorna deferred_update_queue_full e não aplica um estado parcial. onSessionUpdate é chamado após a reconciliação bem-sucedida para permitir que um runtime inicie ou estenda replay.

leave() envia LeaveSession para a casa configurada. A camada chamadora coordena o encerramento; destroy() interrompe os listeners e destrói bindings, router e sender injetados. O bridge assume ownership desses três objetos. stop() desconecta os listeners sem destruir os componentes e permite start() novamente.

Esse bridge não cria Machine, não carrega ROM, não cria TVs/telões e não inicia a emulação. Também não sincroniza clock ou estado CPU/VDP/PSG para espectadores tardios; histórico de controles por timestamp é uma timeline de entradas, não um savestate. O teste usa sinais simulados e verifica a ordem/lifecycle, não RemoteEvents reais no Roblox Studio.

## SessionInputTimelineReplayer.lua

SessionInputTimelineReplayer reconstrói uma Machine local nova usando checkpoints completos de entrada P1/P2 recebidos por GetReplaySnapshot:

    local replayer = SessionInputTimelineReplayer.new({
        machine = machine,
        region = machine.vdp.region,
    })
    assert(replayer:load(replaySnapshot))

A timeline precisa começar em sequence 0 exatamente em startedAt, ser contígua, ter timestamps e revisões não regressivos, e terminar em um estado que corresponda ao snapshot autoritativo. historyComplete deve ser true; quando o buffer circular já descartou o início da sessão, load() retorna history_incomplete sem resetar a Machine.

Chame advance(maxInstructions) em lotes limitados (por exemplo, 1.000–2.000 instruções por frame) até retornar done = true. O módulo usa Machine:step(), preserva os ciclos inteiros consumidos e aplica cada checkpoint na primeira fronteira de instrução em ou após seu timestamp. Depois de carregado, extend(replay) aceita uma consulta posterior somente se house/session/start time forem iguais, a timeline continuar completa e todos os checkpoints existentes permanecerem um prefixo byte-a-byte equivalente em seus campos; eventos adicionais são anexados sem resetar Machine. getSnapshot() informa totalTStates, targetTStates, instruções executadas, eventos aplicados e estado final. O overshoot até a próxima instrução é real e visível; o executor Z80 ainda não é intercalado em M-cycles, portanto isso não é precisão de T-state.

O replayer deve receber uma Machine recém-criada com a mesma ROM licenciada e as mesmas opções de mapper/região que a sessão usava. Não transmite ROM nem cria uma fonte de ROM. O replay drena/discarda PCM antigo para que o áudio do passado não seja reproduzido ao espectador; a saída visual só deve ser iniciada depois da conclusão do catch-up. O módulo não opera sobre sessões sem histórico completo e não deve ser usado como substituto de savestate para timeline truncada.

A suíte usa uma Machine sintética com instruções de quatro T-states; valida checkpoints P1/P2, promoção, PAL/NTSC, lotes limitados, overshoot e rejeição de historyComplete=false. Não comprova sincronização com ROM real ou execução na Engine Roblox.

## StudioAudioStreamWriterAdapter.lua

O adaptador implementa o contrato `writeMonoSamples(samples)` usado pelo EmulationRunner e converte cada amostra em Float32 num buffer Luau. Ele respeita `AudioStreamWriter:Space()`, envia somente a quantidade de frames disponível por `Write({buffer})` e mantém uma fila limitada quando há backpressure. Se a fila enche, descarta as amostras mais antigas para impedir latência crescente. `getSnapshot()` expõe contagens aceitas, escritas, descartadas e clipadas.

O adaptador recebe um AudioStreamWriter mono já criado e ligado a um destino por um Wire; não cria a topologia de áudio. O writer usa 48.000 Hz e Float32, portanto a Machine deve ser construída com `sampleRate = 48000` para evitar drift/reamostragem:

    local audioAdapter = StudioAudioStreamWriterAdapter.new({
        writer = audioStreamWriter,
        buffer = buffer,
        monoLayout = Enum.AudioChannelLayout.Mono,
        sampleRate = 48000,
    })

    local runner = EmulationRunner.new({
        machine = machine,
        surface = surface,
        runService = game:GetService("RunService"),
        onAudioSamples = function(samples)
            audioAdapter:writeMonoSamples(samples)
        end,
    })

**Limite crítico de plataforma:** a documentação atual marca AudioStreamWriter como disponível somente no Roblox Studio e indisponível em Team Create. Portanto este adaptador é um caminho de validação/prototipagem no Studio, não a solução de áudio de uma experiência publicada. Não substitua este limite por AudioPlayer/Sound com um asset estático: isso não fornece entrada de PCM em tempo real. A integração de áudio para produção permanece bloqueada até existir uma API de síntese PCM suportada no runtime publicado ou outra estratégia licenciada e de baixa latência. Fonte: https://create.roblox.com/docs/reference/engine/classes/AudioStreamWriter.


## HouseSessionRuntime.lua

HouseSessionRuntime conecta SessionInputClientBridge, EmulationRunner e SessionInputTimelineReplayer para uma única casa. O bootstrap da experiência deve construir uma Machine com a ROM e opções licenciadas corretas, compartilhar essa mesma instância entre runner e replayer e injetar os serviços reais:

    local runtime = HouseSessionRuntime.new({
        bridge = bridge,
        runner = runner,
        replayer = replayer,
        heartbeatSignal = game:GetService("RunService").Heartbeat,
        spawn = task.spawn,
        getServerTimeNow = function()
            return workspace:GetServerTimeNow()
        end,
        replayInstructionsPerSecond = 480000,
        maxInstructionsPerHeartbeat = 10000,
        refreshIntervalSeconds = 2,
    })
    assert(runtime:start())

No primeiro SessionUpdate, o runtime interrompe o runner, suspende a aplicação de updates ao router/sender e solicita GetReplaySnapshot em uma tarefa assíncrona. A Machine é reconstruída desde o primeiro checkpoint e avançada em lotes limitados no Heartbeat. O orçamento base é proporcional ao deltaTime do Heartbeat (replayInstructionsPerSecond) e limitado por maxInstructionsPerHeartbeat, evitando usar sempre o mesmo número de instruções em taxas de atualização diferentes. Se a reconstrução consumir tempo suficiente, uma consulta subsequente estende o prefixo já reproduzido sem resetar a Machine. Somente após alcançar o snapshot mais recente o bridge drena os updates pendentes e o runner volta a executar. Uma timeline truncada, inválida ou não autorizada deixa o runner parado; o runtime não inicia uma máquina vazia para um espectador tardio.

O módulo trata session_ended, desconecta Heartbeat e bridge em stop(), invalida requisições assíncronas antigas e expõe fase/contadores em getSnapshot(). stop() não destrói a Machine, superfície ou bridge; o chamador mantém ownership dos componentes injetados. O callback getServerTimeNow deve usar o relógio compartilhado Workspace:GetServerTimeNow no cliente. A reconstrução ainda executa instruções inteiras, não savestates nem M-cycles; o orçamento de instruções e o refresh de 2 s são parâmetros de desempenho/latência, não garantias de sincronização exata. O runtime não cria casas, TVs/telões, remotes, catálogo de jogos nem carregador de ROM. Testes automatizados usam doubles; execução real deve ser validada no Roblox Studio.
