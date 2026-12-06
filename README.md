# Gearsystem for Roblox

Projeto de emulador Sega Master System em Luau para Roblox, com uma experiência social de casas e sessões multiplayer independentes.

## Estrutura

- `src/ReplicatedStorage/Gearsystem/Core` — núcleo de emulação (Z80, memória/barramento, cartucho, VDP, PSG e FM opcional).
- `src/ServerScriptService/Gearsystem/World` — casas, sessões, jogadores P1/P2 e espectadores.
- `src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface` — menus, biblioteca, controles e apresentação nas TVs/telões.
- `tests` — estratégia e futura suíte de validação.
- `docs/ARCHITECTURE.md` — arquitetura, responsabilidades e modelo de execução.

## Estado atual

Neste momento o repositório contém a estrutura inicial e documentação de arquitetura. O emulador ainda não está implementado nem validado em Roblox Studio. Não considerar esta base executável como emulador até que CPU, memória/cartucho, VDP, áudio e integração tenham testes executados.

## Desenvolvimento

O projeto usa um mapeamento inicial para Rojo em `default.project.json`. Os scripts Luau e testes serão adicionados incrementalmente, com commits pequenos e verificáveis.

## ROMs e licenciamento

Não incluir ROMs comerciais no repositório. Usar apenas ROMs próprias, de domínio público ou devidamente licenciadas. Antes de adaptar código do Gearsystem upstream, verificar e cumprir a GPL-3.0 e preservar os avisos aplicáveis.
