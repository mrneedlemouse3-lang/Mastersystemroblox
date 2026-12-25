# Testes e critérios de validação

A estrutura de testes deve evoluir em camadas:

1. CPU: opcodes, flags, registradores, prefixos, interrupções e ciclos T.
2. Memória/cartucho: espelhamento, bancos, mappers e limites de ROM.
3. VDP: modos, registradores, interrupções, sprites, scroll e timing.
4. Áudio: PSG, FM opcional, mixer e integração com a API Roblox.
5. Integração: ROMs de teste sintéticas e, quando legalmente permitido, jogos licenciados.
6. World: isolamento de casas, P1/P2, promoção de P2 e espectadores.

## Como executar todos os testes no Roblox Studio

Com o projeto sincronizado pelo Rojo e aberto no Roblox Studio, execute no Command Bar:

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("RunCoreTests"))
    assert(tests.run())
    print("Gearsystem Core, World and SessionService tests passed")

O executor chama as 27 suítes listadas em `tests/RunCoreTests.lua`, incluindo HouseRegistryTests, HouseDiscoveryTests, WorldSessionServiceTests e WorldRuntimeTests. Cada suíte também pode ser executada individualmente, requerendo o respectivo ModuleScript na pasta ServerStorage/GearsystemTests e chamando sua função `run()`.

## Como executar no Luau CLI

Com o interpretador Luau construído a partir da mesma release fixada pela CI:

    python3 tests/run_luau_cli_tests.py .tools/luau-build/luau

O script copia `src/` e `tests/` para uma pasta temporária, traduz somente as expressões de importação de ModuleScripts Roblox para caminhos relativos aceitos pelo Luau CLI e executa as mesmas funções `run()` das 27 suítes determinísticas. A árvore original do projeto não é modificada. O harness não simula serviços ou APIs da Engine Roblox.

## WorldRuntimeTests.lua

Verifica ordem de inicialização (HouseDiscovery antes de SessionService), abortagem se a descoberta falhar, rollback da descoberta se o serviço falhar, idempotência, ordem de encerramento e tentativa de limpeza da descoberta mesmo quando SessionService:stop() lança erro. Usa dependências simuladas e não prova funcionamento de Instances, RemoteEvents ou outros serviços reais da Engine.

## Critério de aprovação

Os módulos retornam uma tabela com a função `run` e usam assert para falhar na primeira divergência. Uma suíte só deve ser marcada como aprovada depois que sua função `run()` terminar sem erro. CI de sintaxe não é, por si só, aprovação funcional.

A CI compila todos os arquivos Luau e executa o conjunto determinístico no Luau CLI. Isso valida lógica testável fora do Studio, mas não é teste de integração da Engine Roblox: apresentação, serviços, rede, EditableImage e áudio real ainda precisam de validação no Roblox Studio.
