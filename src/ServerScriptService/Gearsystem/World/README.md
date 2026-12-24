# Gearsystem World

Responsável pela propriedade das casas, sessões independentes e papéis multiplayer. Esta camada não executa instruções Z80, não instancia VDP/PSG e não transmite frames ou áudio.

## SessionManager.lua

SessionManager é um coordenador puro de domínio mantido no ServerScriptService. SessionService.lua liga os RemoteEvents do servidor ao gerenciador e deve ser iniciado pelo bootstrap de servidor do jogo. A leitura de replay valida o UserId como inteiro positivo seguro (até 9007199254740991) antes de consultar casa, sessão ou histórico. Um usuário pode ocupar apenas uma vaga ativa P1/P2 por vez entre todas as casas; ele pode continuar como espectador em várias sessões. Recebe callbacks confiáveis do servidor:
- isHouseOwner(houseId, userId) autoriza quem pode iniciar um jogo naquela casa.
- resolveGame(gameId) resolve o identificador em um registro de jogo controlado pelo servidor e retorna {gameId, title, playerCount}; playerCount deve ser 1 ou 2.
- canJoinPlayer2(houseId, userId) valida quem pode ocupar P2.
- canWatchHouse(houseId, userId) valida espectadores.

A seleção de jogo não aceita quantidade de jogadores enviada pelo cliente: a capacidade P1/P2 vem do catálogo confiável. Um início cria uma sessão única por casa, atribui o proprietário como P1 e publica um snapshot sem expor ROM, objetos internos ou dados privados de outros serviços.

## HouseRegistry.lua

HouseRegistry mantém registros vivos em memória e índices por ID e referência de modelo. O bootstrap confiável do servidor deve validar o modelo e então chamar `register({id, ownerUserId, model})`. `resolve(houseId)` e `resolveByModel(model)` retornam o registro original. `unregister(houseId, expectedRecord)` protege contra remoção atrasada de um registro substituto.

## HouseDiscovery.lua

HouseDiscovery observa os filhos diretos de um container fornecido pelo bootstrap confiável do servidor. Um candidato precisa ser um `Model` e declarar `GearsystemHouseId` (string não vazia) e `OwnerUserId` (inteiro positivo seguro, até 9007199254740991). Modelos sem o atributo de ID são ignorados; candidatos com ID em branco, proprietário ausente ou proprietário inválido são rejeitados e reportados por `onError(reason, model)` com `invalid_house_id`, `missing_house_owner` ou `invalid_house_owner`. Se a leitura de qualquer atributo falhar, o candidato é rejeitado com `house_attribute_read_failed`, em vez de ser silenciosamente ignorado ou classificado como metadado ausente.

O adapter conecta `ChildAdded` e `ChildRemoved` antes da enumeração inicial. `start()` é idempotente e transacional: falha de conexão, enumeração ou registro limpa listeners e somente os registros que esta instância criou. Inclusões inválidas após a inicialização são reportadas sem interromper o listener. `stop()` desconecta e remove os registros rastreados com identidade esperada. Os testes também verificam rollback de uma enumeração inicial parcialmente concluída, preservação de registros pertencentes a outros componentes e retry após corrigir a causa da falha.

O módulo não cria o container, não atribui atributos, não instancia RemoteEvents, não valida proximidade e não inicia sessões. O bootstrap ainda deve escolher um container confiável, garantir que atributos e modelos sejam configurados pelo servidor e conectar o registry ao SessionService. A descoberta observa somente filhos diretos.
