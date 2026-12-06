# Gearsystem for Roblox

Projeto de emulador Sega Master System em Luau para Roblox, com uma experiência social de casas e sessões multiplayer independentes.

## Estrutura

- src/ReplicatedStorage/Gearsystem/Core — núcleo de emulação (Z80, memória/barramento, cartucho, VDP, PSG e FM opcional).
- src/ServerScriptService/Gearsystem/World — casas, sessões, jogadores P1/P2 e espectadores.
- src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface — menus, biblioteca, controles e apresentação nas TVs/telões.
- tests — testes determinísticos iniciais e critérios de validação.
- docs/ARCHITECTURE.md — arquitetura, mapa de memória e responsabilidades.

## Estado atual

A base inicial agora contém RAM de trabalho, barramento de memória Z80 e paginação ROM pelo mapper Sega padrão, além de módulos de teste sintéticos. Ainda não há CPU Z80, VDP, áudio ou integração jogável, e os testes ainda precisam ser executados em Luau CLI ou Roblox Studio. Não considerar esta base um emulador executável até que os componentes de hardware e a integração sejam implementados e validados.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em default.project.json. Os scripts Luau e testes serão adicionados incrementalmente, com commits pequenos e verificáveis.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. Antes de adaptar código do Gearsystem upstream, verificar e cumprir a GPL-3.0 e preservar os avisos aplicáveis.