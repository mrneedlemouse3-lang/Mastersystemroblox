# Testes e critérios de validação

A estrutura de testes deve evoluir em camadas:

1. CPU: opcodes, flags, registradores, prefixos, interrupções e ciclos T.
2. Memória/cartucho: espelhamento, bancos, mappers e limites de ROM.
3. VDP: modos, registradores, interrupções, sprites, scroll e timing.
4. Áudio: PSG, FM opcional, mixer e integração com a API Roblox.
5. Integração: ROMs de teste sintéticas e, quando legalmente permitido, jogos licenciados.
6. World: isolamento de casas, P1/P2, promoção de P2 e espectadores.

## Teste inicial de RAM

MemoryTests.lua é um ModuleScript de testes determinísticos para Core/Memory.lua.
Com o projeto sincronizado pelo Rojo e aberto no Roblox Studio, execute:

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("MemoryTests"))
    assert(tests.run())
    print("Gearsystem RAM tests passed")

O teste cobre o mapa de 8 KiB de RAM de trabalho em $C000-$DFFF, o espelhamento
em $E000-$FFFF, escrita ignorada fora da RAM, truncamento para 8 bits, reset e
wrap de endereços de 16 bits.

IMPORTANTE: os testes foram adicionados, mas ainda não foram executados em Luau
CLI ou Roblox Studio. Não considerar o resultado aprovado até executar o comando
acima num ambiente real.
