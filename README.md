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

A base contém RAM do sistema, barramento de memória, paginação ROM pelo mapper Sega padrão, banco de registradores Z80 e ULA Z80 parcial de 8 bits. Existem testes para RAM, mapper, barramento, ULA e registradores; ainda precisam ser executados em Luau CLI ou Roblox Studio. Ainda não há CPU Z80 completa, VDP, áudio ou integração jogável. Não considerar esta base um emulador executável até que os componentes de hardware e a integração sejam implementados e validados.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes são adicionados incrementalmente na branch de desenvolvimento, com commits pequenos e verificáveis.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. O repositório Gearsystem upstream declara GPL-3.0; antes de adaptar código dele, verificar as obrigações aplicáveis e preservar os avisos de copyright. A licença final deste projeto deve ser definida antes da distribuição.