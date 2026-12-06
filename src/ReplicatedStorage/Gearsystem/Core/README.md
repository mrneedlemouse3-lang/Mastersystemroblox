# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- SegaMapper.lua: leitura de ROM por bancos de 16 KiB, com os primeiros 1 KiB fixos no banco 0 e registradores Sega em $FFFC-$FFFF.
- Bus.lua: barramento de memória do Z80 que encaminha leituras da janela de cartucho e da RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada.
- Z80ALU.lua: helpers puros de 8 bits para aritmética, comparação e lógica, retornando resultado e flags.

## ULA Z80 de 8 bits

A ULA implementa ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC e DEC. As flags S, Z, Y, H, X, P/V, N e C são calculadas explicitamente. CP preserva o valor de A (o chamador decide não escrever o resultado) e trata os bits X/Y com o valor do operando. INC/DEC preservam o carry anterior.

A ULA não executa opcodes nem controla registradores. Ela ainda não implementa operações de 16 bits, rotações/deslocamentos, DAA, instruções CB/ED/DD/FD, comportamento Q, ciclos de memória, interrupções ou temporização.

## Limitações conhecidas

- O mapper cobre apenas o mapeamento padrão de ROM da Sega. RAM de cartucho, deslocamento de bancos, variantes do mapper e mappers de terceiros ainda não estão implementados.
- O barramento cobre somente o espaço de memória de 64 KiB. Portas de I/O Z80 são um espaço separado e serão implementadas em uma interface própria.
- Não existe CPU Z80 conectada ao barramento ainda.
- Os testes estão escritos, mas precisam ser executados em Luau CLI ou Roblox Studio antes de serem considerados aprovados.

## Componentes planejados

- CPU Z80 completa e temporização por ciclos T
- portas de I/O, interrupções e controle de DMA/acesso ao VDP quando aplicável
- cartucho, detecção de cabeçalho e mappers adicionais
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.