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

A base contém RAM do sistema, barramentos separados de memória e I/O, paginação ROM pelo mapper Sega padrão, banco de registradores, ULA de 8 bits, executor Z80 parcial com entrada INT de nível e um VDP inicial com VRAM/CRAM, registradores, portas $BE/$BF, sincronização de IRQ de frame/raster, relógio NTSC/PAL, renderização/composição de fundo e sprites Mode 4 em 256×192 e uma classe Machine que liga CPU, RAM, mapper, barramentos e VDP. Existem testes para RAM, mapper, barramentos, VDP, ULA, registradores e execução de instruções; ainda precisam ser executados em Luau CLI ou Roblox Studio. Não há CPU Z80 completa, timing VDP/HCounter ciclo-a-ciclo, PSG/FM, controles, saída gráfica Roblox ou experiência jogável, e a base ainda não é um emulador de jogos pronto.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes são adicionados incrementalmente na branch de desenvolvimento, com commits pequenos e verificáveis.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. O repositório Gearsystem upstream declara GPL-3.0; antes de adaptar código dele, verificar as obrigações aplicáveis e preservar os avisos de copyright. A licença final deste projeto deve ser definida antes da distribuição.