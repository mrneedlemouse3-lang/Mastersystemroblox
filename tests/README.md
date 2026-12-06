# Testes e critérios de validação

A estrutura de testes deve evoluir em camadas:

1. CPU: opcodes, flags, registradores, prefixos, interrupções e ciclos T.
2. Memória/cartucho: espelhamento, bancos, mappers e limites de ROM.
3. VDP: modos, registradores, interrupções, sprites, scroll e timing.
4. Áudio: PSG, FM opcional, mixer e integração com a API Roblox.
5. Integração: ROMs de teste sintéticas e, quando legalmente permitido, jogos licenciados.
6. World: isolamento de casas, P1/P2, promoção de P2 e espectadores.

## Como executar os testes no Roblox Studio

Com o projeto sincronizado pelo Rojo e aberto no Roblox Studio, execute cada módulo no Command Bar ou em um script de teste.

### RAM

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("MemoryTests"))
    assert(tests.run())
    print("Memory tests passed")

### Mapper Sega

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("SegaMapperTests"))
    assert(tests.run())
    print("Sega mapper tests passed")

### Barramento de memória

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("BusTests"))
    assert(tests.run())
    print("Bus tests passed")

Os testes do mapper usam uma ROM sintética cujos bancos contêm valores distintos, verificando a janela fixa de 1 KiB, a seleção das três janelas de 16 KiB, registradores e leitura de bytes ausentes no último banco. Os testes do barramento verificam a separação cartucho/RAM, o espelhamento de RAM e a escrita simultânea dos registradores do mapper na RAM.

## Critério de aprovação

Os módulos retornam uma tabela com a função run e usam assert para falhar na primeira divergência. Um teste só deve ser marcado como aprovado depois de ser executado em Luau CLI ou Roblox Studio. Até lá, os arquivos são testes escritos e revisados estaticamente, não resultados de execução.

A compatibilidade com jogos reais exige testes adicionais de CPU, cartucho, VDP, áudio e temporização.