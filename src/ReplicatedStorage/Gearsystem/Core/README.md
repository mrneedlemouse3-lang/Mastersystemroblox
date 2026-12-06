# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- SegaMapper.lua: leitura de ROM por bancos de 16 KiB, com os primeiros 1 KiB fixos no banco 0 e registradores Sega em $FFFC-$FFFF.
- Bus.lua: barramento de memória separado do espaço de I/O, que encaminha leituras da janela de cartucho e da RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada.
- IOPortBus.lua: espaço de I/O Z80 de 16 bits, com registro de handlers pelos 8 bits inferiores, leitura open-bus configurável e callbacks que recebem o endereço completo.
- VDP.lua: estado CPU-visível inicial do VDP SMS: 16 KiB VRAM, 32 bytes CRAM, registradores R0-R10, protocolo de controle em dois bytes, buffer de leitura e status/linha de interrupção de frame.
- Machine.lua: instancia CPU, RAM, mapper/cartucho, barramento de memória, portas de I/O e VDP; avança o VDP pelo número de T-states de cada instrução executada e sincroniza a linha INT na fronteira de instrução.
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

## VDP: interface CPU, memória e renderização Mode 4

A implementação CPU-facing do VDP mantém VRAM de 16 KiB, CRAM de 32 bytes, registradores R0-R10, endereço de 14 bits, latch de dois bytes, modos de acesso e buffer de leitura antecipada. A criação aceita `VDP.new({ hardwareProfile = "sms1" })` ou `VDP.new({ hardwareProfile = "sms2" })`; o padrão é SMS2.

- Porta $BE: leitura usa read-ahead buffer; escrita grava VRAM nos modos que não sejam CRAM e atualiza o buffer; em modo CRAM grava seis bits por entrada nos 32 bytes.
- Porta $BF: duas escritas formam comandos de endereço/operação ou escrita em R0-R10. Leitura do status e acesso à porta de dados cancelam uma sequência incompleta.
- Status: bit 7 identifica VBlank pending (0 identifica H-Line pending); bit 6 é sprite overflow e bit 5 sprite collision. A leitura limpa VBlank/H-Line e os flags de sprite, além da latch de controle.
- A linha INT combina VINT pending + R1.IE0 e HINT pending + R0.IE1. `syncCPUInterrupt(cpu)` sincroniza esse nível com a entrada INT da CPU, usando $FF/RST $38 como byte padrão de IM 0. O scheduler deve sincronizar a linha após mudanças do VDP.

### Fundo Mode 4

O renderizador cobre a resolução padrão de 256×192:
- `renderBackgroundLine(scanline)` retorna 256 índices de paleta (0–31) e uma máscara booleana de prioridade por pixel.
- `renderBackgroundFrame()` retorna 192 linhas de pixels e de prioridade.
- Tiles 8×8 são decodificados em 4 bpp a partir de quatro planos de bits; atributos little-endian da name table contêm índice do tile, flip horizontal/vertical, seleção de paleta e prioridade.
- R2 seleciona a base da name table; R8 controla scroll horizontal com os três bits inferiores como fine scroll (a faixa esquerda correspondente é preenchida com backdrop); R9 controla scroll vertical. R7 seleciona a cor de borda/backdrop na segunda metade da CRAM.
- R0 implementa blank da coluna esquerda, habilitação de HINT, trava de H-scroll nas 16 primeiras linhas e trava de V-scroll nas oito colunas finais. R1 bit5 habilita VINT.
- `beginFrame()` captura R9 uma vez por quadro; a renderização de frame completa chama esse método automaticamente.
- `getPaletteRGB(index)` expande cada canal de CRAM de dois para oito bits.

### Sprites Mode 4 e composição

- `renderSpriteLine(scanline)` avalia a SAT de até 64 sprites, respeitando o terminador $D0 e o limite de oito sprites intersectando uma linha. A tabela Y ocupa os primeiros 64 bytes; pares X/padrão começam em SAT+$80.
- R5 seleciona a base da SAT; R6 seleciona a metade de VRAM usada pelos padrões de sprite.
- R1 seleciona altura 8×8/8×16 e a magnificação 1×/2×. R0 bit 3 desloca todos os sprites oito pixels à esquerda e bit 5 mascara visualmente a coluna esquerda. O perfil SMS1 amplia horizontalmente somente os quatro primeiros sprites do buffer por linha, enquanto SMS2 amplia os oito; ambos mantêm a ampliação vertical.
- Sprites usam sempre a segunda paleta (índices 17–31); cor zero é transparente. A máscara de coluna esquerda oculta pixels de sprite nessa região, mas a avaliação SAT/overflow continua ocorrendo com o display desabilitado; colisão não é gerada quando a saída do display está desabilitada. Em 8×16, o índice de padrão é alinhado a um número par e a metade inferior usa o tile seguinte.
- Entradas anteriores da SAT têm prioridade visual sobre as posteriores. Sobreposição de pixels opacos sinaliza colisão. O nono sprite intersectando a linha sinaliza overflow; o primeiro índice recusado também fica disponível no snapshot de depuração.
- `renderFrame()` compõe fundo e sprites, deixando pixels de fundo com prioridade cobrirem sprites.

Renderização e avaliação de sprite são determinísticas e independentes de Roblox, mas ainda não reproduzem o tempo de barramento por ciclo.

### Temporização do VDP e interrupções

`advanceTStates(tStateCount, cpu?)` avança o relógio do VDP em T-states agregados da Z80:
- NTSC: 228 T-states por scanline e 262 scanlines por frame; PAL: 230 T-states e 313 scanlines.
- A leitura do V-counter pela porta $7E usa os intervalos SMS padrão: NTSC 192-line $00–$DA/$D5–$FF e PAL $00–$F2/$BA–$FF.
- R10 é contado no HBlank modelado (203 T-states após o início da linha). O contador diminui nas scanlines 0–192; sob underflow nas linhas ativas, HINT fica pendente; underflow na linha 192 é suprimido. R10 $C0–$FF não gera HINT no modo padrão de 192 linhas.
- VINT fica pendente aproximadamente 202 T-states após o início da scanline 192. HINT usa aproximadamente 203 T-states. Esses offsets foram arredondados de medidas de master clock; não reproduzem frações de T-state nem HCounter completo.
- HINT habilitado por R0.IE1 (bit 4); VINT habilitado por R1.IE0 (bit 5). Ler o status $BF limpa as duas fontes pendentes; bit 7 distingue VINT (1) de HINT (0).
- A porta $7E devolve o V-counter atual. Captura de light gun/TH e o H-counter via $7F ainda não estão implementados.

Quando `cpu` é passado, a linha INT é sincronizada no final de cada chamada de `advanceTStates`; a CPU ainda aceita interrupções entre instruções completas, não no meio de M-cycles. Para reduzir o erro, o scheduler deve avançar o VDP após cada instrução executada, usando o T-state retornado por `Z80CPU:step()`.

Ainda faltam modos de 224/240 linhas, timing HCounter/ciclo-a-ciclo, wait states reais durante display ativo, atualização de imagem via EditableImage e integração com Color3. A imagem é fornecida como índices de paleta, não como objeto gráfico Roblox.

## Testes

MachineTests cobre a montagem do console completo, CPU escrevendo no VDP pelas portas reais, sincronização do clock CPU/VDP, reset de componentes, perfil PAL/SMS1 e VINT chegando à CPU. VDPTests cobre VRAM/CRAM, protocolo de portas, status/IRQ, escrita via CPU, renderização de fundo Mode 4 e sprites: SAT/terminador, 8×8 e 8×16, zoom, shift, limite de oito, overflow, colisão e composição por prioridade. Z80CPUTests cobre carregamento e fluxo de dados, ULA integrada, flags, DAA em soma/subtração BCD, rotações do acumulador, instruções IN/OUT imediatas e ED, modos de interrupção, pilha CALL/RET, JR condicional, ADD HL,BC, RST, wrap de PC, HALT, DI/EI e runFor. IOPortBusTests cobre mapeamento, despacho, endereços completos, open-bus e remoção de handlers. Z80ALUTests inclui verificação exaustiva de DAA e das quatro rotações para todos os valores de A e ambos os estados de carry. Os testes estão escritos, mas precisam ser executados em Luau CLI ou Roblox Studio antes de serem considerados aprovados.

## Componentes planejados

- CPU Z80 completa com prefixos, interrupções e temporização por ciclos T
- dispositivos concretos no espaço de I/O: portas de VDP, PSG, controle e integração das interrupções
- cartucho, detecção de cabeçalho, RAM de cartucho e mappers adicionais
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.

## Máquina SMS integrada

`Machine.new(romBytes, options)` cria uma instância independente do console com RAM, mapper Sega, barramento de memória, barramento de I/O, VDP e CPU Z80. Opções atuais: `region = "ntsc" | "pal"`, `hardwareProfile = "sms1" | "sms2"`, `ramFillValue`, `unmappedIOValue` e estado inicial opcional em `cpuState`.

- `step()` executa uma instrução Z80 completa ou acknowledge de interrupção, avança o VDP pelo mesmo total agregado de T-states e sincroniza a linha INT.
- `runFor(tStateBudget)` executa instruções inteiras até atingir ou ultrapassar o orçamento, avançando CPU e VDP em conjunto.
- `reset(cpuState?)` restaura CPU, VDP, mapper, RAM e relógio sem perder o mapeamento das portas de I/O.
- `getVideoFrame()` retorna o frame de índices de paleta Mode 4 e a máscara de prioridade, sem dependência de EditableImage/Color3.
- `getSnapshot()` fornece relógios, registradores e estado do vídeo para diagnóstico.

A máquina integra os dispositivos, mas a temporização continua instrução-granular: o VDP avança após cada instrução inteira, então uma linha/IRQ pode ser percebida pela CPU na próxima fronteira de instrução. Ainda não há espera de barramento, callback de M-cycle, clock de PSG, entrada de controles, memory control ports ou apresentação em Roblox.
