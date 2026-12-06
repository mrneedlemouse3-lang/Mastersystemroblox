# Testes e critérios de validação

A estrutura de testes deve evoluir em camadas:

1. CPU: opcodes, flags, registradores, prefixos, interrupções e ciclos T.
2. Memória/cartucho: espelhamento, bancos, mappers e limites de ROM.
3. VDP: modos, registradores, interrupções, sprites, scroll e timing.
4. Áudio: PSG, FM opcional, mixer e integração com a API Roblox.
5. Integração: ROMs de teste sintéticas e, quando legalmente permitido, jogos licenciados.
6. World: isolamento de casas, P1/P2, promoção de P2 e espectadores.

Não marcar testes como aprovados sem executá-los em Luau/Roblox Studio e registrar o ambiente e o resultado.