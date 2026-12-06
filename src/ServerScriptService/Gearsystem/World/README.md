# Gearsystem World

Responsável pela propriedade das casas, sessões independentes e papéis multiplayer. Esta camada não executa instruções Z80, não instancia VDP/PSG e não transmite frames ou áudio.

## SessionManager.lua

SessionManager é um coordenador puro de domínio mantido no ServerScriptService. Um usuário pode ocupar apenas uma vaga ativa P1/P2 por vez entre todas as casas; ele pode continuar como espectador em várias sessões. Recebe callbacks confiáveis do servidor:

- isHouseOwner(houseId, userId) autoriza quem pode iniciar um jogo naquela casa.
- resolveGame(gameId) resolve o identificador em um registro de jogo controlado pelo servidor e retorna {gameId, title, playerCount}; playerCount deve ser 1 ou 2.
- canJoinPlayer2(houseId, userId) valida quem pode ocupar P2.
- canWatchHouse(houseId, userId) valida espectadores.

A seleção de jogo não aceita quantidade de jogadores enviada pelo cliente: a capacidade P1/P2 vem do catálogo confiável. Um início cria uma sessão única por casa, atribui o proprietário como P1 e publica um snapshot sem expor ROM, objetos internos ou dados privados de outros serviços.

## Operações

- startSession(houseId, ownerUserId, gameId) cria uma sessão quando o solicitante é o proprietário e o jogo existe no catálogo.
- joinPlayer2(houseId, userId) ocupa o segundo controle apenas se o jogo declarar dois jogadores e o callback do servidor autorizar a entrada.
- addSpectator(houseId, userId) registra um espectador sem ocupar os slots de controle.
- submitInput(houseId, userId, inputEpoch, sequence, button, pressed) valida papel ativo, geração atual da associação do jogador, botão, estado e sequência monotônica. inputEpoch é renovado ao entrar numa nova vaga e rejeita pacotes atrasados de uma participação anterior; ao promover P2 a P1, a geração e a sequência atuais são preservadas. Retorna um evento pequeno com casa, sessão, slot P1/P2, geração e sequência para o servidor retransmitir.
- leave(houseId, userId) libera P2 quando ele sai; quando P1 sai com P2 presente, promove P2 sem alterar sessionId e carrega o estado dos botões mantidos para P1; quando não há P2, encerra a sessão.
- removeUserFromAllSessions(userId) encerra todos os papéis do jogador quando ele desconecta, removendo espectadores, liberando P2 ou promovendo P2 quando o P1 sai. A camada de serviço Roblox deve chamá-lo em Players.PlayerRemoving.\n- getActivePlayerHouseId(userId) consulta a casa que o usuário controla.\n- getSnapshot(houseId) retorna a visão da sessão, gerações de entrada atuais e cópias defensivas dos estados de botão; getRole(houseId, userId) consulta o papel atual.

A camada de integração futura deve conectar esses eventos a RemoteEvents, validar presença/proximidade e retransmitir as transições aos clientes. Cada cliente executa localmente sua própria máquina determinística; o servidor valida e ordena entradas e coordena os papéis. Vídeo e áudio não devem trafegar pelo servidor.

## Requisitos de experiência

- cada casa possui sessão independente;
- P1 escolhe/inicia o jogo;
- P2 só ocupa o segundo controle quando o catálogo confiável declara dois jogadores;
- espectadores não ocupam slots;
- ao sair P2, apenas P2 é liberado;
- ao sair P1 com P2 presente, P2 é promovido sem reiniciar a sessão nem perder o estado atual dos botões;
- o servidor valida propriedade da sessão e comandos de entrada.

