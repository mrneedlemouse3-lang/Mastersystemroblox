# Gearsystem for Roblox

Projeto de emulador Sega Master System em Luau para Roblox, com uma experiência social de casas e sessões multiplayer independentes.

## Estrutura

- src/ReplicatedStorage/Gearsystem/Core — núcleo de emulação (Z80, memória/barramento, cartucho, VDP, PSG e FM opcional).
- src/ServerScriptService/Gearsystem/World — casas, sessões, jogadores P1/P2 e espectadores.
- src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface — menus, biblioteca, controles e apresentação nas TVs/telões.
- tests — testes determinísticos iniciais e critérios de validação.
- docs/ARCHITECTURE.md — arquitetura e responsabilidades.
- docs/GEARSYSTEM_REFERENCE.md — snapshot técnico upstream e observações de licença.

## Estado atual

A base contém RAM, barramentos de memória e I/O, mapper Sega, register file e executor Z80 parcial, VDP com renderização/composição Mode 4, clock NTSC/PAL e IRQs aproximadas, PSG SN76489 com quatro canais e captura PCM mono opcional, além de portas digitais de controles P1/P2. A classe Machine conecta CPU, RAM, mapper, VDP, PSG e controles; os testes cobrem também integração Z80→PSG e leitura dos joypads. Os testes foram escritos e revisados, mas ainda precisam ser executados em Luau CLI ou Roblox Studio. Não há CPU Z80 completa, timing VDP/HCounter ciclo-a-ciclo, FM/YM2413, saída gráfica/áudio Roblox ou experiência jogável. O projeto ainda não é um emulador pronto para executar jogos comerciais.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes são adicionados incrementalmente na branch `bootstrap/gearssystem-foundation`, com commits pequenos e verificáveis. O núcleo não carrega ROMs de arquivos nem reproduz áudio/vídeo por APIs Roblox nesta etapa; as saídas atuais são estruturas de frame e amostras PCM para integração posterior.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. O repositório Gearsystem upstream declara GPL-3.0; antes de adaptar código dele, verificar as obrigações aplicáveis e preservar os avisos de copyright. A licença final deste projeto deve ser definida antes da distribuição.