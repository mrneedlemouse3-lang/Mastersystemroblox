# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- SegaMapper.lua: leitura de ROM por bancos de 16 KiB, com os primeiros 1 KiB fixos no banco 0 e registradores Sega em $FFFC-$FFFF.
- Bus.lua: barramento de memória do Z80 que encaminha leituras da janela de cartucho e da RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada.
- Z80Registers.lua: pares primários/alternativos, IX/IY, SP/PC/WZ, I/R e estado IFF1/IFF2/IM.
- Z80ALU.lua: helpers puros de 8 bits para aritmética, comparação e lógica, retornando resultado e flags.

## Estado Z80

O módulo Z80Registers fornece acesso a pares de 16 bits e às metades de 8 bits, inclui EX AF,AF' e EXX, e incrementa R sem alterar seu bit 7. O reset padrão segue os valores iniciais usados pelo Gearsystem de referência (AF=$0040, SP=$DFF0, IX/IY=$FFFF, PC=$0000); isso é um perfil do emulador para inicialização determinística, não uma afirmação de valores universais de power-on do processador físico.

## ULA Z80 de 8 bits

A ULA implementa ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC e DEC. As flags S, Z, Y, H, X, P/V, N e C são calculadas explicitamente. CP não altera A por si só (o chamador decide não gravar o resultado) e trata os bits X/Y com o valor do operando. INC/DEC preservam o carry anterior.

A ULA não executa opcodes nem controla registradores. Ela ainda não implementa operações de 16 bits, rotações/deslocamentos, DAA, instruções CB/ED/DD/FD, comportamento Q, ciclos de memória, interrupções ou temporização.

## Limitações conhecidas

- O mapper cobre apenas o mapeamento padrão de ROM da Sega. RAM de cartucho, deslocamento de bancos, variantes do mapper e mappers de terceiros ainda não estão implementados.
- O barramento cobre somente o espaço de memória de 64 KiB. Portas de I/O Z80 são um espaço separado e serão implementadas em uma interface própria.
- O núcleo ainda não possui decodificador nem executor de instruções Z80.
- Os testes estão escritos, mas precisam ser executados em Luau CLI ou Roblox Studio antes de serem considerados aprovados.

## Componentes planejados

- CPU Z80 completa e temporização por ciclos T
- portas de I/O, interrupções e controle do VDP
- cartucho, detecção de cabeçalho e mappers adicionais
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.