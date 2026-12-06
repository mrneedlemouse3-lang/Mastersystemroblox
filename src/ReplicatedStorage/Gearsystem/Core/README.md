# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- SegaMapper.lua: leitura de ROM por bancos de 16 KiB, com os primeiros 1 KiB fixos no banco 0 e registradores Sega em $FFFC-$FFFF.
- Bus.lua: barramento de memória separado do espaço de I/O, que encaminha leituras da janela de cartucho e da RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada.
- IOPortBus.lua: espaço de I/O Z80 de 16 bits, com registro de handlers pelos 8 bits inferiores, leitura open-bus configurável e callbacks que recebem o endereço completo.
- VDP.lua: estado CPU-visível inicial do VDP SMS: 16 KiB VRAM, 32 bytes CRAM, registradores R0-R10, protocolo de controle em dois bytes, buffer de leitura e status/linha de interrupção de frame.
- Z80Registers.lua: pares primários/alternativos, IX/IY, SP/PC/WZ, I/R e estado IFF1/IFF2/IM.
- Z80ALU.lua: helpers puros de 8 bits para aritmética, comparação e lógica, retornando resultado e flags.
- Z80CPU.lua: executor incremental de instruções base e de uma fatia do grupo ED, usando register file, ULA, barramento de memória e I/O opcional.

## Estado Z80

O módulo Z80Registers fornece acesso a pares de 16 bits e às metades de 8 bits, inclui EX AF,AF' e EXX, e incrementa R sem alterar seu bit 7. O reset padrão segue os valores iniciais usados pelo Gearsystem de referência (AF=$0040, SP=$DFF0, IX/IY=$FFFF, PC=$0000); isso é um perfil do emulador para inicialização determinística, não uma afirmação de valores universais de power-on do processador físico.

## ULA Z80 de 8 bits

A ULA implementa ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC e DEC. As flags S, Z, Y, H, X, P/V, N e C são calculadas explicitamente. CP não altera A por si só (o chamador decide não gravar o resultado) e trata os bits X/Y com o valor do operando. INC/DEC preservam o carry anterior.

## Executor Z80: subconjunto atual

Z80CPU executa um subconjunto de instruções base, incluindo:

- NOP, HALT, DI e EI.
- LD r,r', LD r,n, LD rr,nn, acessos básicos usando BC/DE/HL e acessos absolutos a A/HL.
- INC/DEC de registradores de 8 e 16 bits e ADD HL,rr.
- ADD/ADC/SUB/SBC/AND/XOR/OR/CP com registrador, (HL) ou imediato.
- JR, JR cc, DJNZ, JP, JP cc, CALL, CALL cc, RET, RET cc e RST.
- PUSH/POP BC, DE, HL e AF; EX AF,AF', EXX, EX DE,HL, LD SP,HL e JP (HL).
- CPL, SCF, CCF, DAA e as rotações do acumulador RLCA/RRCA/RLA/RRA.
- IN A,(n), OUT (n),A, IN r,(C), IN (C), OUT (C),r e OUT (C),0; o prefixo ED também implementa IM 0/1/2.

Cada step executa uma instrução completa e retorna o total agregado de T-states dessa instrução. runFor consome instruções inteiras até atingir ou ultrapassar o orçamento solicitado. O contador R é incrementado no fetch do opcode e nos ciclos repetidos de HALT.

## Limitações explícitas do executor

O executor não é um Z80 completo nem ciclo-a-ciclo. Ainda faltam a maior parte dos grupos CB/ED/DD/FD, operações de 16 bits ADC/SBC, rotações e deslocamentos prefixados, instruções de bloco, callbacks de cada M-cycle, wait states, comportamento Q e validação adicional de flags/ciclos. A fatia ED atual implementa apenas IN/OUT (C) e IM 0/1/2. O executor também aceita pedidos externos de INT/NMI, implementa prioridade NMI, retorno de HALT e atraso de EI.

Os opcodes não implementados geram erro explícito. HALT permanece ativo até receber uma NMI ou uma INT habilitada por IFF1. O chamador pode solicitar interrupções latched por requestNMI()/requestInterrupt(dataBusByte) ou fornecer uma linha INT de nível por setInterruptLine(). O VDP expõe syncCPUInterrupt(cpu) para sincronizar seu estado de frame/IE0 com a linha INT; a fonte de temporização do VBlank ainda precisa ser implementada.

## VDP: interface CPU, memória e renderização inicial

A fatia do VDP implementa VRAM de 16 KiB, CRAM de 32 bytes (cada entrada é limitada a seis bits), os onze registradores SMS, o endereço de 14 bits, o código de acesso de dois bits e o buffer de leitura antecipada.

- Porta $BE: acesso de dados. Leituras devolvem o buffer e preparam o próximo byte de VRAM; escritas em modos diferentes de CRAM escrevem VRAM e atualizam o buffer; modo CRAM grava nos 32 bytes de CRAM.
- Porta $BF: duas escritas consecutivas configuram endereço/operação ou escrevem R0-R10. A primeira escrita atualiza o byte baixo do endereço e arma a sequência; leitura do status ou acesso à porta de dados cancela a sequência incompleta.
- Status: bit 7 indica interrupção de frame pendente, bit 6 overflow de sprites e bit 5 colisão. Ler o status limpa esses flags e reinicia a sequência de controle.
- A linha de interrupção de frame depende do pending flag e do bit IE0 de R1. O produtor real do VBlank ainda será o temporizador de scanlines do VDP. syncCPUInterrupt(cpu) transmite o estado da linha para a CPU; deve ser chamado pelo scheduler após mudanças do VDP e antes da próxima oportunidade de atendimento de INT.

O módulo pode ser ligado ao IOPortBus por `mapToIOBus`. O primeiro renderizador Mode 4 para a resolução padrão de 256×192 está implementado no plano de fundo:
- `renderBackgroundLine(scanline)` retorna 256 índices de paleta (0-31) e uma máscara booleana de prioridade por pixel.
- `renderBackgroundFrame()` retorna 192 linhas de pixels e 192 linhas de prioridade.
- Tiles 8×8 são decodificados em 4 bpp a partir de quatro planos de bits por linha; a name table little-endian fornece índice de tile, flips horizontal/vertical, banco de paleta e prioridade.
- R2 seleciona a base da name table; R8/R9 controlam scroll horizontal/vertical; R0 implementa left-column blank, horizontal lock nas 16 primeiras linhas e vertical lock nas oito colunas finais.
- `beginFrame()` captura R9, pois o scroll vertical é amostrado no início do frame. `renderBackgroundFrame()` chama essa captura automaticamente; o scheduler que renderizar linhas individualmente deve chamar `beginFrame()` uma vez antes da primeira linha.
- `getPaletteRGB(index)` converte uma entrada CRAM 2-bit-per-channel em canais RGB de 8 bits.

Sprites, composição foreground/background, modos de 224/240 linhas, temporização de scanlines/VBlank, contador de linha, IRQ por linha e espera de acesso durante vídeo ativo ainda não existem. A geração automática de interrupção de frame continua dependente do futuro scheduler.

## Testes

VDPTests cobre VRAM, CRAM, comandos, buffer de leitura, wrap de endereço, escrita de registradores, status, habilitação da interrupção, sincronização da linha INT, escrita de tiles via CPU e renderização Mode 4 com bitplanes, flips, paletas, prioridade, scroll, locks, backdrop e frame 256×192. Z80CPUTests cobre carregamento e fluxo de dados, ULA integrada, flags, DAA em soma/subtração BCD, rotações do acumulador, instruções IN/OUT imediatas e ED, modos de interrupção, pilha CALL/RET, JR condicional, ADD HL,BC, RST, wrap de PC, HALT, DI/EI e runFor. IOPortBusTests cobre mapeamento, despacho, endereços completos, open-bus e remoção de handlers. Z80ALUTests inclui verificação exaustiva de DAA e das quatro rotações para todos os valores de A e ambos os estados de carry. Os testes estão escritos, mas precisam ser executados em Luau CLI ou Roblox Studio antes de serem considerados aprovados.

## Componentes planejados

- CPU Z80 completa com prefixos, interrupções e temporização por ciclos T
- dispositivos concretos no espaço de I/O: portas de VDP, PSG, controle e integração das interrupções
- cartucho, detecção de cabeçalho, RAM de cartucho e mappers adicionais
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.