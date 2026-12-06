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

A base contém parser TMR SEGA não-invasivo com metadata de região/tamanho/checksum e produto BCD, RAM, barramentos de memória e I/O, mapper Sega com SRAM opcional de cartucho 8/16/32 KiB, registro de habilitação $3E com gating de cartucho/RAM/joypads, register file e executor Z80 parcial (prefixo CB completo, mapa ED de 256 códigos para perfil NMOS e primeira fatia DD/FD para IX/IY (inclui DDCB/FDCB)), VDP com renderização/composição Mode 4 e clock NTSC/PAL aproximado, PSG SN76489 com quatro canais e captura PCM mono opcional, além de portas digitais P1/P2. A classe Machine conecta CPU, RAM, mapper, MemoryControl, VDP, PSG e controles; os testes escritos cobrem integração Z80→PSG, leitura dos joypads e gating de memória, overlays de SRAM e persistência de SRAM no reset da máquina. Os testes de CPU agora também percorrem todos os opcodes DDCB/FDCB e os caminhos básicos de I/O em bloco; foram escritos e revisados; o GitHub Actions já compilou sintaticamente src/ e tests/ com Luau 0.749, mas as funções run() ainda precisam ser executadas em um harness Roblox ou Roblox Studio. Não há CPU Z80 completa (parte de DD/FD ainda pendente e sem M-cycle), timing VDP/HCounter ciclo-a-ciclo, FM/YM2413, verificação de checksum limitada ao BIOS SMS Export/mapper Sega e às faixas suportadas, além de detecção automática de SRAM/mapper por header, persistência de SRAM em DataStore, saída gráfica/áudio Roblox ou experiência jogável. O projeto ainda não é um emulador pronto para executar jogos comerciais.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes são adicionados incrementalmente na branch `bootstrap/gearssystem-foundation`, com commits pequenos e verificáveis. O núcleo não carrega ROMs de arquivos, não inclui BIOS e não reproduz áudio/vídeo por APIs Roblox nesta etapa; as saídas atuais são estruturas de frame e amostras PCM para integração posterior. O valor inicial do registrador $3E é $AB, um perfil de execução direta de cartucho equivalente ao estado comum após a seleção do cartucho pelo BIOS, e não uma simulação do power-on físico.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. O repositório Gearsystem upstream declara GPL-3.0; antes de adaptar código dele, verificar as obrigações aplicáveis e preservar os avisos de copyright. A licença final deste projeto deve ser definida antes da distribuição.