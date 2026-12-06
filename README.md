# Gearsystem for Roblox

Projeto de emulador Sega Master System em Luau para Roblox, com uma experiência social de casas e sessões multiplayer independentes.

## Estrutura

- src/ReplicatedStorage/Gearsystem/Core — núcleo de emulação (Z80, memória/barramento, cartucho, VDP, PSG e FM opcional).
- src/ServerScriptService/Gearsystem/World — sessões por casa, papéis P1/P2, espectadores, RemoteEvents e limpeza de desconexões.
- src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface — clock local da máquina, FrameSurface compartilhada e adaptadores de entrada/saída/controles.
- tests — testes determinísticos do Core, das sessões World e critérios de validação.
- docs/ARCHITECTURE.md — arquitetura e responsabilidades.
- docs/GEARSYSTEM_REFERENCE.md — snapshot técnico upstream e observações de licença.

## Estado atual

A base contém parser TMR SEGA não-invasivo com metadata de região/tamanho/checksum e produto BCD, RAM, barramentos de memória e I/O, mapper Sega com SRAM opcional de cartucho 8/16/32 KiB, registro de habilitação $3E com gating de cartucho/RAM/joypads, register file e executor Z80 parcial (prefixo CB completo, mapa ED de 256 códigos para perfil NMOS e primeira fatia DD/FD para IX/IY (inclui DDCB/FDCB)), VDP com renderização/composição Mode 4 e clock NTSC/PAL aproximado, PSG SN76489 com quatro canais e captura PCM mono opcional, além de portas digitais P1/P2. A classe Machine conecta CPU, RAM, mapper, MemoryControl, VDP, PSG e controles. O EmulationRunner fornece o clock de reprodução local NTSC/PAL, limita backlog e apresenta frames concluídos pela FrameSurface compartilhada; também encaminha PCM a adaptadores injetados. O SessionInputRouter aplica snapshots versionados e eventos de controle P1/P2 validados pelo servidor à Machine local, incluindo revisão monotônica por entrada, epochs/sequências, promoção de P2, rejeição de eventos atrasados e reset dos botões quando um jogador perde acesso à casa. O SessionManager também mantém um histórico circular limitado de estados P1/P2 timestamped pelo relógio compartilhado do servidor, protegido por autorização no SessionService; isso é uma base para replay, não sincroniza sozinho o estado CPU/VDP/PSG. SessionService pode expor essa timeline por uma RemoteFunction GetReplaySnapshot opcional, revalidando a casa e a participação do jogador; o bridge cliente pode solicitá-la, mas ainda não existe executor de replay nem savestate CPU/VDP/PSG. O StudioAudioStreamWriterAdapter valida o caminho PCM para AudioStreamWriter no Studio, mas essa API é Studio-only e não serve à experiência publicada. A CI compila os scripts Luau com a release 0.749 e executa as 22 suítes determinísticas do Core e World no intérprete Luau; isso valida a lógica do núcleo fora do Roblox Studio, mas não substitui testes de integração na Engine. Não há CPU Z80 completa (parte de DD/FD ainda pendente e sem M-cycle), timing VDP/HCounter ciclo-a-ciclo, FM/YM2413, verificação de checksum limitada ao BIOS SMS Export/mapper Sega e às faixas suportadas, além de detecção automática de SRAM/mapper por header, persistência de SRAM em DataStore, áudio reproduzido pela plataforma Roblox, bootstrap que conecte runner/router ao ciclo de vida das sessões/casas, sincronização temporal/estado para espectadores tardios e experiência jogável. O projeto ainda não é um emulador pronto para executar jogos comerciais.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes são adicionados incrementalmente na branch `bootstrap/gearssystem-foundation`, com commits pequenos e verificáveis. O núcleo não carrega ROMs de arquivos nem inclui BIOS; a camada Interface possui FrameSurface e EmulationRunner para apresentar frames e avançar uma Machine local por clock NTSC/PAL; SessionInputRouter já adapta eventos server-validated às portas locais; ainda falta conectar runner/router ao ciclo de vida de cada sessão/casa, coordenar o início/sincronização entre clientes e validar frame pacing no Studio; PCM do PSG tem adaptador experimental para AudioStreamWriter somente no Studio; ainda falta uma solução de saída PCM suportada no runtime publicado. O valor inicial do registrador $3E é $AB, um perfil de execução direta de cartucho equivalente ao estado comum após a seleção do cartucho pelo BIOS, e não uma simulação do power-on físico.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. O repositório Gearsystem upstream declara GPL-3.0; antes de adaptar código dele, verificar as obrigações aplicáveis e preservar os avisos de copyright. A licença final deste projeto deve ser definida antes da distribuição.
