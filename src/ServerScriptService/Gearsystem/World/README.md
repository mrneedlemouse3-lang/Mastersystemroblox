# Gearsystem World

Responsável pela propriedade das casas, sessões independentes e papéis multiplayer. Esta camada não executa instruções Z80, não instancia VDP/PSG e não transmite frames ou áudio.

## SessionManager.lua

SessionManager é um coordenador puro de domínio mantido no ServerScriptService. SessionService.lua liga os RemoteEvents do servidor ao gerenciador e deve ser iniciado pelo bootstrap de servidor do jogo. Um usuário pode ocupar apenas uma vaga ativa P1/P2 por vez entre todas as casas; ele pode continuar como espectador em várias sessões. Recebe callbacks confiáveis do servidor:

- isHouseOwner(houseId, userId) autoriza quem pode iniciar um jogo naquela casa.
- resolveGame(gameId) resolve o identificador em um registro de jogo controlado pelo servidor e retorna {gameId, title, playerCount}; playerCount deve ser 1 ou 2.
- canJoinPlayer2(houseId, userId) valida quem pode ocupar P2.
- canWatchHouse(houseId, userId) valida espectadores.

A seleção de jogo não aceita quantidade de jogadores enviada pelo cliente: a capacidade P1/P2 vem do catálogo confiável. Um início cria uma sessão única por casa, atribui o proprietário como P1 e publica um snapshot sem expor ROM, objetos internos ou dados privados de outros serviços.

## Operações

- startSession(houseId, ownerUserId, gameId) cria uma sessão quando o solicitante é o proprietário e o jogo existe no catálogo.
- joinPlayer2(houseId, userId) ocupa o segundo controle apenas se o jogo declarar dois jogadores e o callback do servidor autorizar a entrada.
- addSpectator(houseId, userId) registra um espectador sem ocupar os slots de controle.
- submitInput(houseId, userId, inputEpoch, sequence, button, pressed) valida papel ativo, geração atual da associação do jogador, botão, estado e sequência monotônica. inputEpoch é renovado ao entrar numa nova vaga e rejeita pacotes atrasados de uma participação anterior; ao promover P2 a P1, a geração e a sequência atuais são preservadas. Sequências e epochs são limitadas a inteiros exatos de até 2^53-1. Cada entrada aceita incrementa session.revision; o evento retransmitido e o snapshot completo carregam a mesma revisão, permitindo rejeitar eventos atrasados sem reaplicar estados antigos.
- releaseUserInputs(houseId, userId) zera os botões mantidos por P1/P2 quando o jogador perde acesso/proximidade. O serviço publica um snapshot controller_reset, sem consumir a sequência de entrada do cliente, evitando controles presos nas máquinas locais.
- leave(houseId, userId) libera P2 quando ele sai; quando P1 sai com P2 presente, promove P2 sem alterar sessionId e carrega o estado dos botões mantidos para P1; quando não há P2, encerra a sessão.
- removeUserFromAllSessions(userId) encerra todos os papéis do jogador quando ele desconecta, removendo espectadores, liberando P2 ou promovendo P2 quando o P1 sai. A camada de serviço Roblox deve chamá-lo em Players.PlayerRemoving.
- getActivePlayerHouseId(userId) consulta a casa que o usuário controla.
- getSnapshot(houseId) retorna a visão da sessão, gerações de entrada atuais e cópias defensivas dos estados de botão; inclui startedAt, contagem/última sequência do histórico e timelineTruncated.
- getReplaySnapshot(houseId) retorna checkpoints cronológicos de estados P1/P2 com serverTime, revision e identidades dos slots. A retenção é limitada (padrão 2048 checkpoints); após a remoção dos registros antigos, historyComplete=false.

SessionService.new recebe Players, os sete RemoteEvents (StartSession, JoinPlayer2, WatchHouse, SubmitInput, LeaveSession, SessionUpdate e RequestResult), resolveHouse, resolveGame, canAccessHouse e getServerTimeNow. Opcionalmente recebe a RemoteFunction GetReplaySnapshot (options.replaySnapshotRemote ou remotes.GetReplaySnapshot); durante start() instala OnServerInvoke e remove seu próprio callback em stop(). Em produção, injete uma closure que chama Workspace:GetServerTimeNow(); testes podem usar um relógio determinístico. inputHistoryCapacity é opcional e limita os checkpoints mantidos por sessão. Rejeições de SubmitInput em RequestResult retornam {reason, inputEpoch, sequence}; o cliente pode descartar apenas a transição local recusada sem perder comandos posteriores ainda em trânsito. O registro de casa deve ter id e ownerUserId confiáveis; canAccessHouse deve fazer uma checagem server-side de presença/proximidade e permissão. O adapter nunca aceita UserId nem contagem de jogadores fornecidos pelo cliente: usa player.UserId e o catálogo. SessionService:start() conecta solicitações e Players.PlayerRemoving; :stop() desconecta. SessionService:getReplaySnapshot(player, houseId) entrega o histórico somente a um membro atual da sessão após revalidar permissão/proximidade. Quando GetReplaySnapshot é configurada, o cliente solicita a mesma operação por InvokeServer(houseId); o Player invocador é fornecido pela Engine, nunca pelo cliente. Há cooldown por jogador de 2 segundos por padrão (replaySnapshotCooldownSeconds ajustável); o limitador é limpo em PlayerRemoving e stop(). Regressões do relógio retornam server_clock_regressed em vez de liberar chamadas antecipadamente. Cada mudança aceita de controle, entrada/saída de P2, promoção e liberação por perda de proximidade gera um checkpoint com horário do servidor. O módulo SessionInputTimelineReplayer, no cliente, reconstrói uma Machine nova desde o reset e reproduz os estados de controle até o horário da resposta, mas só quando historyComplete=true e a sequência inicial zero foi preservada. Ele avança em instruções inteiras, não restaura savestates CPU/VDP/PSG e ainda não está conectado automaticamente ao ciclo de vida do cliente/casa.
O callback canAccessHouse é verificado ao iniciar, entrar, assistir e em toda mudança de botão, para impedir que um jogador continue controlando após sair da área autorizada. Se um controlador perder acesso enquanto mantém um botão pressionado, o serviço limpa o estado e retransmite um snapshot controller_reset. Updates são enviados apenas a membros ativos ou jogadores para os quais canAccessHouse retorna true. O bootstrap deve criar os RemoteEvents em ReplicatedStorage, construir os resolvers a partir do registro real das casas/biblioteca e iniciar o serviço. Cada cliente executa localmente sua própria máquina determinística; o servidor valida e ordena entradas e coordena os papéis. Vídeo e áudio não devem trafegar pelo servidor.

## Requisitos de experiência

- cada casa possui sessão independente;
- P1 escolhe/inicia o jogo;
- P2 só ocupa o segundo controle quando o catálogo confiável declara dois jogadores;
- espectadores não ocupam slots;
- ao sair P2, apenas P2 é liberado;
- ao sair P1 com P2 presente, P2 é promovido sem reiniciar a sessão nem perder o estado atual dos botões;
- o servidor valida propriedade da sessão e comandos de entrada.


## Adaptador de entrada no cliente

SessionInputRouter.lua fica em StarterPlayerScripts/Gearsystem/Interface. Ele consome o formato de SessionUpdate.OnClientEvent(houseId, eventData, snapshot), aplica p1InputState/p2InputState e eventos eventData.input às portas locais de controle. O adaptador deve ser conectado antes de chamar WatchHouse ou StartSession.

O servidor continua sendo a fonte de verdade: clientes enviam pedidos SubmitInput com inputEpoch e sequência; SessionService valida o jogador, a vaga e a proximidade da casa e retransmite apenas eventos aceitos. Cada entrada aceita incrementa a revisão e é acompanhada pelo snapshot completo da mesma revisão. O router aplica esse snapshot canônico e rejeita um evento cuja revisão já tenha sido ultrapassada, mesmo quando sua sequência ainda não é conhecida localmente. Cada cliente aplica o estado à sua própria Machine; áudio e vídeo não passam pelo servidor.

Esse encaminhamento de botões não é, por si só, sincronização de emulação. O projeto ainda precisa coordenar o início de cada máquina, resolver ROMs de forma licenciada para cada cliente e definir como sincronizar/reconstruir o estado de espectadores que entram depois do início.


## HouseRegistry.lua

HouseRegistry mantém registros de casas vivos em memória. O bootstrap confiável do servidor deve validar o modelo e então chamar `register({id, ownerUserId, model})`. `model` deve ser uma referência de objeto (por exemplo, uma Instance do Roblox), não um nome, caminho textual, booleano ou número; referências ausentes retornam `missing_house_model` e valores primitivos retornam `invalid_house_model`. IDs duplicados são rejeitados; `resolve(houseId)` retorna o mesmo registro usado por `SessionService.resolveHouse`; `isOwner(houseId, userId)` pode alimentar `SessionManager.isHouseOwner`. `unregister(houseId, expectedRecord)` aceita uma identidade esperada para impedir que uma rotina de limpeza atrasada remova um registro substituto. O módulo não descobre modelos, não define regras de proximidade e não cria RemoteEvents; esses passos permanecem responsabilidade do bootstrap de servidor.


A validação de `ownerUserId` aceita apenas inteiros positivos finitos dentro do intervalo seguro de inteiros do Luau (`1` a `9007199254740991`). Valores fracionários, não finitos, não positivos ou acima desse limite são rejeitados antes de alterar o registro.


### Unicidade da referência do modelo

Um mesmo objeto de modelo não pode aparecer em dois registros, mesmo quando os IDs são diferentes. register retorna false, "house_model_already_registered" nesse caso. Isso mantém a relação entre casa física, autorização de proprietário e sessão sem aliases ambíguos. A verificação ocorre antes de inserir o registro e não altera a contagem em caso de rejeição.


### Consulta por referência física

`HouseRegistry:resolveByModel(model)` retorna o registro associado à referência única de modelo, ou `nil, reason` para referência inválida/não registrada. A consulta não descobre nem valida hierarquias do Workspace; ela apenas resolve referências que o bootstrap confiável já registrou. Após `unregister`, a referência deixa de ser resolvida. O chamador continua responsável por observar a destruição/remoção do modelo e executar a limpeza com `expectedRecord`.

### Índice reverso por modelo

O registry mantém também um índice `model -> record`, atualizado na mesma operação de registro/remoção que o índice por ID. `resolveByModel(model)` usa esse índice para consulta em tempo esperado constante, sem percorrer todos os registros. Uma remoção só apaga a entrada reversa quando ela ainda aponta para o mesmo registro, preservando a proteção de identidade contra limpeza atrasada. O índice não observa destruição de Instances: o bootstrap continua responsável por chamar `unregister`.

### Descoberta server-side de casas

`HouseDiscovery.lua` observa os filhos diretos de um container fornecido pelo bootstrap confiável do servidor. Um candidato precisa ser um `Model` e declarar os atributos `GearsystemHouseId` (string não vazia) e `OwnerUserId` (inteiro positivo seguro). Modelos sem o atributo de ID são ignorados; candidatos marcados com proprietário ausente ou identidade inválida são rejeitados e reportados por `onError(reason, model)`.

O adapter conecta `ChildAdded` e `ChildRemoved` antes da enumeração inicial para reduzir a janela de corrida. `start()` é idempotente e transacional: falha ao conectar/enumerar ou ao registrar um candidato limpa listeners e somente os registros que esta instância conseguiu criar. Inclusões inválidas após a inicialização são reportadas em `getLastError()`/callback sem interromper o listener. `stop()` desconecta e remove os registros rastreados com a identidade esperada.

O módulo não cria o container, não atribui atributos, não instancia RemoteEvents, não valida proximidade e não inicia sessões. O bootstrap ainda deve escolher um container confiável, garantir que atributos e modelos sejam configurados pelo servidor e conectar o registry ao SessionService. A descoberta observa somente filhos diretos; modelos aninhados precisam ser colocados diretamente no container dedicado ou tratados por um adapter futuro.
