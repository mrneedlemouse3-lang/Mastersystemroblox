# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- CartridgeHeader.lua: inspeção não-invasiva do cabeçalho TMR SEGA em $1FF0/$3FF0/$7FF0, com metadados de região, código de tamanho, checksum armazenado e comprimento real da ROM; não escolhe mapper nem SRAM.
- SegaMapper.lua: ROM em bancos de 16 KiB, primeiros 1 KiB fixos no banco 0, registradores $FFFC-$FFFF e SRAM opcional de 8/16/32 KiB nos modos de slot 2 e janela $C000-$FFFF.
- Bus.lua: barramento de memória separado do espaço de I/O, que encaminha leituras da janela de cartucho, overlays de SRAM e RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada quando a RAM está habilitada e não há overlay SRAM; os bits de port $3E podem desabilitar cartucho e RAM interna.
- MemoryControl.lua: registrador de habilitação $3E, ativo-baixo, com espelhos em portas pares $00-$3E; controla slot de cartucho, RAM interna e interface de joypads. Perfil inicial $AB simula o estado comum após o BIOS selecionar um cartucho; não simula a inicialização física com BIOS.
- IOPortBus.lua: espaço de I/O Z80 de 16 bits, com handlers por direção nos 8 bits inferiores, leitura open-bus configurável e composição de read/write de dispositivos diferentes no mesmo endereço (como VDP read + PSG write em $7E/$7F); conflitos na mesma direção são rejeitados.
- VDP.lua: VDP SMS com 16 KiB VRAM, 32 bytes CRAM, registradores R0-R10, portas de dados/controle, renderização Mode 4, sprites, VINT/HINT, V-counter $7E e H-counter $E9-$FF/$00-$93 em $7F com latch de TH; a fase é aproximada pelo relógio agregado NTSC/PAL e não é M-cycle.
- PSG.lua: PSG SN76489 determinístico com três canais de tom, ruído tonal/branco/periódico, escrita latch/data em $7E/$7F, atenuação, clock /16 e captura PCM mono opcional.
- ControllerPorts.lua: dois joypads digitais ativos em nível baixo, portas $DC/$DD, controle TH via $3F com callback de transições para o latch H-counter do VDP, endereços espelhados SMS e bloqueio quando bit 2 de $3E desabilita o chip de controles.
- Machine.lua: instancia CPU, RAM, mapper/cartucho, barramentos, VDP, PSG e controles; conecta transições TH dos joypads ao latch H-counter, avança os dispositivos pelo total agregado de T-states de cada instrução e expõe metadata TMR SEGA/checksum no snapshot.
- Z80Registers.lua: pares primários/alternativos, IX/IY, SP/PC/WZ, I/R e estado IFF1/IFF2/IM.
- Z80ALU.lua: helpers puros de 8 bits para aritmética, comparação e lógica, retornando resultado e flags.
- Z80CPU.lua: executor incremental do subconjunto base, CB completo, todos os 256 códigos ED no perfil NMOS (instruções, aliases e NOPs reservados), latch Q para SCF/CCF no perfil Zilog NMOS e primeira fatia DD/FD para IX/IY (pares, bytes altos/baixos, endereçamento indexado e DDCB/FDCB), usando register file, ULA e barramentos.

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
- PUSH/POP BC, DE, HL e AF; EX AF,AF', EXX, EX DE,HL, EX (SP),HL, LD SP,HL e JP (HL). Os prefixos DD/FD também incluem PUSH/POP IX/IY, EX (SP),IX/IY, LD SP,IX/IY e JP (IX/IY).
- CPL, SCF, CCF, DAA, rotações do acumulador RLCA/RRCA/RLA/RRA e prefixo CB: RLC/RRC/RL/RR/SLA/SRA/SLL/SRL, BIT, RES e SET.
- IN A,(n), OUT (n),A, IN r,(C), IN (C), OUT (C),r e OUT (C),0; ED inclui ADC/SBC HL,rr, LD (nn),rr/LD rr,(nn), NEG, RETN/RETI, LD I/R, LD A,I/R, RRD/RLD, LDI/LDD/LDIR/LDDR, CPI/CPD/CPIR/CPDR, INI/IND/INIR/INDR, OUTI/OUTD/OTIR/OTDR e IM 0/1/2 com aliases 46/4E/66/6E (IM0), 56/76 (IM1) e 5E/7E (IM2). Todos os outros bytes ED reservados são NOPs de dois bytes. DD/FD incluem IX/IY byte/pair operations, indexed `(IX+d)/(IY+d)` loads, stores, ALU, INC/DEC, DDCB/FDCB bit operations, plus prefix-ignore/chain behavior.

Cada step executa uma instrução completa e retorna o total agregado de T-states dessa instrução. runFor consome instruções inteiras até atingir ou ultrapassar o orçamento solicitado. O contador R é incrementado no fetch do opcode e nos ciclos repetidos de HALT. Em operações de bloco, o scheduler atual trata cada repetição como uma execução completa do opcode ED; a aceitação de interrupções ainda só ocorre entre chamadas `step()`.


### Prefixos DD/FD: indexação IX/IY

O executor cobre uma primeira fatia das instruções indexadas do Z80. `LD IX/IY,nn` (14 T), `INC/DEC IX/IY` (10 T), `ADD IX/IY,rr` (15 T), `LD (nn),IX/IY` e `LD IX/IY,(nn)` (20 T), `PUSH IX/IY` (15 T), `POP IX/IY` (14 T), `EX (SP),IX/IY` (23 T), `JP (IX/IY)` (8 T) e `LD SP,IX/IY` (10 T) estão decodificados. As metades `IXH/IXL/IYH/IYL` também são tratadas nas operações de registrador de 8 bits, incluindo INC/DEC e ALU.

O endereçamento `(IX+d)/(IY+d)` interpreta `d` como deslocamento de 8 bits com sinal. Foram adicionados LD entre registradores e memória indexada, LD imediato para memória indexada (o deslocamento vem antes do imediato), operações ALU com `(IX+d)/(IY+d)` e INC/DEC da memória indexada. Se uma operação de LD combina `(IX+d)` com H/L, o outro operando usa H/L normal, não IXH/IXL. Prefixos DD/FD repetidos usam o último prefixo; um prefixo antes de ED é ignorado para a decodificação ED, mas seu M1 acrescenta quatro T-states. Também existem os grupos DDCB/FDCB: BIT (20 T) e operações que leem/modificam/escrevem (23 T). A suíte de CPU percorre todos os 256 bytes finais para cada prefixo indexado. Nas variantes DDCB/FDCB com campo de registrador diferente de 6, o resultado é copiado para o registrador codificado além de ser escrito em memória; esta extensão não documentada precisa de validação em variantes de silício.

A cobertura ainda não deve ser chamada de DD/FD completa. Os opcodes que continuam ausentes, as flags/WZ nos casos menos comuns, prefixos redundantes em combinações mais complexas e as diferenças dos clones ainda precisam de comparação com ROMs de diagnóstico e referências validadas. Os ciclos são totais agregados por instrução, não fases M-cycle; o scheduler não aceita interrupções no meio de instruções indexadas.


### Estado interno WZ/MEMPTR (perfil Z80 NMOS)

WZ representa o latch interno conhecido como MEMPTR; não é um registrador acessível por instruções normais, e o nome não aparece no manual oficial da Zilog. Ele foi reconstruído por testes em hardware Z80, pois seus bits 11 e 13 podem afetar as flags X/Y em BIT n,(HL). A implementação assume o comportamento NMOS Zilog como perfil principal; clones podem divergir.

- BIT n,(HL) não substitui WZ por HL: os bits X/Y vêm de WZ anterior (bits 11 e 13). BIT n,(IX+d)/(IY+d) primeiro coloca o endereço efetivo em WZ e então usa esses bits. BIT em registrador usa o próprio operando como fonte X/Y.
- Loads de A a partir de (BC), (DE) ou (nn) deixam WZ em endereço +1. Stores de A para essas formas deixam o byte alto de WZ igual a A e o byte baixo igual ao byte baixo do endereço +1.
- Loads/stores de pares por endereço absoluto deixam WZ em nn+1. EX (SP),HL/IX/IY deixa o novo par carregado da pilha em WZ. ADD/ADC/SBC HL/IX/IY,rr deixa o valor antigo do par de destino +1. RLD/RRD deixam WZ em HL+1.
- JP nn, CALL nn, JP cc,nn e CALL cc,nn carregam o destino em WZ, inclusive quando uma condição de JP/CALL não é satisfeita. JR, DJNZ, RET/RETI/RETN e RST atualizam WZ quando efetivamente transferem o fluxo; JP (HL/IX/IY) não altera WZ.
- IN A,(n) usa A anterior como byte alto e deixa WZ em endereço completo +1. OUT (n),A deixa o byte alto igual a A e incrementa apenas o byte baixo do porto. IN r,(C) e OUT (C),r deixam WZ em BC+1.
- LDI/LDD não alteram WZ. Em LDIR/LDDR, cada iteração que repete deixa WZ em PC+1 (endereço do prefixo mais um); a iteração final não altera o latch. CPI/CPD incrementam/decrementam o WZ anterior; CPIR/CPDR que repetem deixam WZ em PC+1, e a iteração final aplica a regra CPI/CPD.
- INI/IND deixam WZ em BC antes de decrementar B, mais/menos um. INIR/INDR repetem a mesma regra a cada transferência. OUTI/OUTD usam BC depois do decremento de B para WZ +1/-1; OTIR/OTDR repetem a regra correspondente a cada transferência. Toda instrução com (IX+d)/(IY+d) deixa WZ no endereço efetivo.

As regras acima são comportamentos internos documentados por engenharia reversa, não garantias publicadas no manual Zilog; as diferenças entre Zilog NMOS, NEC e clones soviéticos são relevantes. A implementação e seus testes são ainda agregados por instrução e não substituem uma ROM de diagnóstico de MEMPTR.


### Latch interno Q — SCF/CCF

A implementação modela o latch Q do perfil Zilog NMOS para os bits não documentados X/Y de SCF e CCF. Q recebe o valor de F quando a instrução escreve explicitamente F pela ULA; instruções sem escrita explícita de F limpam Q. O contador interno do register file distingue uma escrita real de F da leitura de F ou da movimentação do par AF: POP AF e EX AF,AF' não contam como escrita de flags.

A fórmula usada para os bits X/Y é `((Q XOR F) OR A) AND $28`. Portanto, quando a instrução anterior escreveu flags e Q=F, X/Y vêm apenas de A; quando a instrução anterior não escreveu flags e Q=0, X/Y combinam A com os bits X/Y anteriores de F. Prefixos DD/FD antes de SCF/CCF limpam o Q anterior antes de executar a instrução. O mesmo contexto de prefixo é aplicado às outras famílias prefixadas.

`Z80CPU:getQ()` expõe o valor para diagnóstico; `Machine:getSnapshot()` inclui o campo `q`. Isso é um modelo do comportamento Zilog NMOS, não uma garantia para todos os fabricantes/clones. Ainda faltam testes de `z80ccf`, `z80ccfscr` e comparação com vários silícios.

## Limitações explícitas do executor

O executor não é um Z80 completo nem ciclo-a-ciclo. Todos os 256 códigos CB estão decodificados para registradores e `(HL)`. Em ED, a cobertura atual inclui IN/OUT (C), IM 0/1/2, ADC/SBC HL,rr, LD (nn),rr/LD rr,(nn), NEG, RETN/RETI, LD I/R,A, LD A,I/R, RRD/RLD e os grupos LDI/LDD/LDIR/LDDR, CPI/CPD/CPIR/CPDR, INI/IND/INIR/INDR, OUTI/OUTD/OTIR/OTDR. DD/FD agora implementam a primeira fatia de IX/IY: LD IX/IY,nn, INC/DEC, ADD IX/IY,rr, LD (nn),IX/IY e LD IX/IY,(nn), IXH/IXL/IYH/IYL, pilha, EX (SP), index, JP/SP indiretos, acesso indexado com deslocamento e grupos DDCB/FDCB. A tabela ED inteira é decodificada para o perfil NMOS, mas aliases, MEMPTR, flags e ciclos ainda exigem validação por diagnóstico; DD/FD ainda não cobrem todos os casos indexados. Também faltam callbacks por M-cycle e wait states; o latch Q básico de SCF/CCF está implementado para o perfil Zilog NMOS, mas precisa de validação com z80ccf/z80ccfscr e de perfis para diferenças entre clones. As operações de I/O em bloco distinguem a fase de entrada da fase de saída: INI/IND usam o BC original no endereço de porta; OUTI/OUTD decrementam B depois de ler (HL) e usam o novo B no byte alto do endereço de saída. Para MEMPTR, INI/IND atualizam WZ a partir do BC original ±1, enquanto OUTI/OUTD usam o BC já decrementado ±1. LDI/LDD não alteram WZ; LDIR/LDDR atualizam em cada repetição e preservam o latch na iteração final; CPI/CPD e CPIR/CPDR seguem regras distintas de atualização e repetição. Estes detalhes foram codificados a partir das referências técnicas, mas ainda precisam de testes de diagnóstico em hardware/emulador de referência. O executor também aceita pedidos externos de INT/NMI, implementa prioridade NMI, retorno de HALT e atraso de EI.

Os opcodes não implementados geram erro explícito. HALT permanece ativo até receber uma NMI ou uma INT habilitada por IFF1. O chamador pode solicitar interrupções latched por `requestNMI()`/`requestInterrupt(dataBusByte)` ou fornecer uma linha INT de nível por `setInterruptLine()`. O VDP expõe syncCPUInterrupt(cpu) e gera pedidos VINT/HINT a partir do relógio agregado de scanlines. A linha INT é sincronizada no final do avanço de cada instrução; ainda não há aceitação de interrupção por M-cycle.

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

## PSG SN76489

`PSG.lua` implementa o modelo determinístico de quatro canais do Master System:
- Três geradores de tom com divisor de 10 bits; no modelo SMS, valores 0 e 1 mantêm a saída em nível alto (comportamento útil para playback PCM). Para divisores 2–1023, a frequência nominal é clock/(32×divisor), com clock de 3.579.545 Hz em NTSC e 3.546.893 Hz em PAL.
- Um canal de ruído que seleciona divisores internos $10/$20/$40 ou o clock do terceiro canal de tom; a realimentação LFSR avança somente nas transições 0→1 do divisor de ruído. O registrador de ruído seleciona ruído branco ou a sequência periódica do SN76489.
- Escrita latch/data compatível com `%1cctdddd` e `%0-DDDDDD`; a seleção de registrador permanece ativa após bytes de continuação e os nibbles de tom são aplicados imediatamente.
- Quatro atenuadores de 4 bits: 0 é volume máximo e 15 é silêncio. A tabela de mixagem usa degraus aproximados de 2 dB, normalizados para mono.
- O clock de entrada é derivado dos T-states por um divisor interno de 16, e a frequência de entrada acompanha a região NTSC/PAL da máquina. O LFSR SMS é modelado com 16 bits e taps 0/3; variantes SG-1000/15-bit não são selecionadas por este modelo.
- `advanceTStates()` avança o relógio sem dependência Roblox. `getMonoSample()` devolve a mistura normalizada atual. Se `sampleRate` for configurado, amostras mono são capturadas num buffer circular limitado e podem ser retiradas por `drainSamples()`.

O mixer é uma aproximação digital, não uma reprodução analógica calibrada. A chamada CPU→PSG ocorre durante a execução da instrução, mas o scheduler atual avança o PSG apenas depois da instrução inteira; a ordem exata do write no ciclo de I/O, aliasing, filtros/nível DC e pequenas diferenças de silício continuam pendentes. O buffer de amostras é uma saída PCM lógica, ainda sem ponte para a API de áudio do Roblox.

## Portas dos controles

`ControllerPorts.lua` expõe os botões Up/Down/Left/Right/Button1/Button2 de P1 e P2. Portas $DC/$DD são ativas em nível baixo e suportam espelhamento padrão ($DC em portas pares $C0-$FE, $DD em ímpares $C1-$FF); escritas em $3F e espelhos ímpares $01-$3F atualizam direção/nível de TH. O padrão é todas as linhas como entrada e não pressionadas. A camada pode ser alimentada por `setButton(player, button, pressed)` ou por `Machine:setControllerButton(...)`.

A implementação atual cobre o joypad digital padrão e leitura básica dos níveis TH; Light Phaser, Sports Pad, reset físico, sinais de TR e protocolos avançados de periféricos ainda não estão modelados.


## Sega Mapper: SRAM de cartucho

`SegaMapper.new(romBytes, {cartridgeRAMSize = 0, cartridgeRAMFillValue = 0})` aceita 0, 8 KiB, 16 KiB ou 32 KiB de SRAM. O padrão é zero (ROM-only). `Machine.new` encaminha `cartridgeRAMSize` e `cartridgeRAMFillValue` ao mapper. A SRAM não é apagada por `SegaMapper:reset()` ou `Machine:reset()`; o armazenamento em disco/bateria no Roblox ainda não está integrado.

O registrador `$FFFC` usa os bits desta implementação do Sega mapper: bit 3 mapeia SRAM no slot 2 (`$8000-$BFFF`); bit 2 seleciona a metade de 16 KiB para esse slot quando existe SRAM de 32 KiB; bit 4 mapeia a primeira janela de 16 KiB da SRAM em `$C000-$FFFF`. Com 8 KiB, o conteúdo é espelhado para preencher janelas de 16 KiB. O bit 2 não seleciona banco para o overlay `$C000-$FFFF`.

Ao ativar bit 4, é necessário desabilitar a RAM interna via porta `$3E` (bit 4 = 1), caso contrário há contenção de barramento no hardware real. O bus dá prioridade ao overlay de SRAM para esse endereço e suprime a escrita na RAM interna, mas o estado recomendado para software/hardware é desligar explicitamente a RAM interna antes de habilitar o overlay. SRAM no slot 2 não exige esse desligamento.

Os bits `$FFFC` 7 (ROM write enable) e 1–0 (bank shift de mapper específico) ainda não são implementados. A decodificação de ROM por banks continua reduzida por `bankCount`, e diferenças entre revisões de mapper e placas precisam de testes específicos.
## Registrador de habilitação de memória $3E

`MemoryControl.lua` modela os bits ativos-baixos do registrador. O perfil inicial `0xAB` mantém o slot de cartucho, a RAM interna e o chip de controles habilitados e desliga BIOS, card e expansão ausentes. Este é o estado de execução após o caminho comum do BIOS carregar um cartucho, e não o valor de power-on da placa real. A porta é espelhada nos endereços pares $00-$3E. `Bus.lua` consulta o bit 6 antes de encaminhar leituras/escritas ao cartucho e o bit 4 antes de acessar a RAM; o bit 2 desativa leituras em $DC/$DD e escritas de controle $3F. VDP e PSG permanecem mapeados separadamente. BIOS real e dispositivos de card/expansão ainda não existem; SRAM de cartucho Sega é opcional e documentada na seção acima.

## Testes

MemoryControlTests verifica bits ativos-baixos, perfil inicial, espelhos e reset. BusTests verifica o bloqueio independente de cartucho e RAM, espelhos de mapper e roteamento da SRAM externa quando mapeada. SegaMapperTests verifica bancos ROM, overlays SRAM e persistência após reset. CartridgeHeaderTests cobre os três offsets TMR, regiões, tamanho, BCD, bytes inválidos, mismatch e faixas de checksum SMS Export suportadas. MachineTests cobre a montagem do console completo, metadata/checksum de cartucho no snapshot, cópias defensivas, CPU escrevendo no VDP/PSG, sincronização de relógios, reset de componentes, perfil PAL/SMS1, VINT na CPU, amostras PCM, leitura de controles e gating de cartucho/RAM/joypads por $3E. PSGTests cobre protocolo latch/data, frequência/volume, ruído e LFSR, divisor de clock, mixer, captura PCM e overflow do buffer. ControllerPortsTests cobre estados ativos-baixos, P1/P2, espelhos $DC/$DD/$3F e linhas TH. VDPTests cobre VRAM/CRAM, protocolo de portas, status/IRQ, escrita via CPU, renderização de fundo Mode 4 e sprites: SAT/terminador, 8×8 e 8×16, zoom, shift, limite de oito, overflow, colisão e composição por prioridade. Z80CPUTests cobre carregamento e fluxo de dados, ULA integrada, flags, DAA em soma/subtração BCD, rotações do acumulador, prefixos CB/ED e DD/FD, modos de interrupção, pilha, instruções indexadas, grupos DDCB/FDCB e runFor. IOPortBusTests cobre mapeamento, despacho, endereços completos, open-bus e remoção de handlers. Z80ALUTests inclui verificação exaustiva de DAA e das quatro rotações para todos os valores de A e ambos os estados de carry. Os testes estão escritos; o workflow GitHub Actions já compilou sintaticamente todos os arquivos src/ e tests/ com Luau 0.749, mas ainda não executou as funções run() das suítes, que dependem do ambiente Roblox.

## Próximos componentes

- Completar o restante dos grupos ED/DD/FD, a CPU Z80 e sua temporização por M-cycle/WAIT
- carregador de ROM/arquivo, extensão do checksum para outros códigos/faixas/BIOS com validação por diagnóstico, decodificação comercial completa do código de produto, detecção automática de SRAM/mapper, persistência de SRAM no Roblox e mappers não-Sega
- VDP cycle-accurate, HCounter e wait states
- saída visual via EditableImage e ponte de áudio PCM para APIs Roblox
- FM/YM2413 opcional e revisão de fidelidade do PSG

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.

## Máquina SMS integrada

`Machine.new(romBytes, options)` cria uma instância independente com RAM, mapper Sega, MemoryControl $3E, barramentos, VDP, PSG, controles e CPU Z80. Opções atuais: `region = "ntsc" | "pal"`, `hardwareProfile = "sms1" | "sms2"`, `memoryControlValue` (padrão $AB para cartucho direto sem BIOS), `ramFillValue`, `unmappedIOValue`, `sampleRate`, `sampleBufferCapacity` e estado inicial opcional em `cpuState`, `cartridgeRAMSize` (0, 8192, 16384 ou 32768) e `cartridgeRAMFillValue`.

- `step()` executa uma instrução Z80 completa ou acknowledge, avança VDP e PSG pelo total agregado de T-states e sincroniza a linha INT.
- `runFor(tStateBudget)` executa instruções inteiras até atingir ou ultrapassar o orçamento, avançando CPU e dispositivos em conjunto.
- `reset(cpuState?)` restaura CPU, VDP, PSG, controles, MemoryControl, mapper, RAM e relógio sem perder os mapeamentos de I/O.
- `drainAudioSamples(maxSamples?)` retira amostras PCM mono se `sampleRate` foi configurado; `setControllerButton(player, button, pressed)` encaminha uma entrada de joypad.
- `getVideoFrame()` retorna o frame de índices de paleta Mode 4 e a máscara de prioridade, sem dependência de EditableImage/Color3.
- `getSnapshot()` fornece relógios, registradores, latch Q, estado do mapper/SRAM, vídeo, áudio, MemoryControl e controles. Também retorna `cartridge` (metadata bruto do TMR SEGA) e `cartridgeChecksum` (resultado independente `verified`/`mismatch`/`incomplete`/`not_checked`); listas e intervalos são cópias defensivas.

A máquina integra os dispositivos no nível de instruções, não de M-cycles: uma escrita em I/O é aplicada durante `Z80CPU:step()`, e os relógios de VDP/PSG avançam pelo total agregado após a instrução. Ainda não há BIOS ou slots card/expansão reais, persistência de SRAM em DataStore/arquivo, RAM/bancos de cartucho em mappers não-Sega, espera de barramento, áudio analógico nem apresentação em EditableImage/Roblox.

## Cabeçalho TMR SEGA de cartucho

`CartridgeHeader.inspect(romBytes)` procura o cabeçalho padrão de 16 bytes nos offsets `$7FF0`, `$3FF0` e `$1FF0`, nessa ordem. Ele verifica a assinatura `TMR SEGA` e expõe o offset encontrado, os dois bytes reservados, checksum armazenado, código de produto BCD quando válido (com bytes crus preservados), revisão, região/sistema, código de tamanho, tamanho declarado e comprimento real do dump.

Os códigos de região reconhecidos são `$3` SMS Japão, `$4` SMS Export, `$5` Game Gear Japão, `$6` Game Gear Export e `$7` Game Gear Internacional. O nibble inferior descreve o tamanho declarado: `$A` 8 KiB, `$B` 16 KiB, `$C` 32 KiB, `$D` 48 KiB, `$E` 64 KiB, `$F` 128 KiB, `$0` 256 KiB, `$1` 512 KiB e `$2` 1 MiB.

`Machine.new()` mantém essa análise em `machine.cartridge`, executa a verificação conservadora `CartridgeHeader.verifyChecksum(..., "sega")` e guarda o resultado em `machine.cartridgeChecksum`; `Machine:getSnapshot()` expõe cópias defensivas de ambos os campos. Cabeçalho ausente, região desconhecida, tamanho divergente ou checksum não aplicável não impedem a criação da máquina. O cabeçalho pode declarar uma faixa menor que o dump real para limitar o checksum verificado no BIOS; portanto, nunca truncar o ROM pelo tamanho declarado.

**Verificação de checksum — escopo conservador:** `CartridgeHeader.verifyChecksum(romBytes, metadata, mapperProfile)` soma bytes em acumulador de 16 bits nos intervalos suportados do BIOS SMS Export quando a ROM está no offset `$7FF0`, a região é `$4` e o perfil de mapper passado é `sega`. São suportados os códigos `$C` (`$0000-$7FEF`), `$E/$F` (mais `$8000-$1FFFF`) e `$0` (mais `$20000-$3FFFF`). O resultado é `verified`, `mismatch`, `incomplete` ou `not_checked`; a verificação não rejeita, corrige nem trunca a ROM. Códigos `$D` e `$2`, Japão, Game Gear, cabeçalhos em outros offsets, faixas desconhecidas e mappers não confirmados continuam sem cálculo. O `Machine` usa o mapper Sega padrão e expõe o resultado em `getSnapshot().cartridgeChecksum`; isso não é detecção automática de mapper nem prova de que um jogo é compatível. O `SegaMapper` continua usando o tamanho real fornecido. A detecção automática de SRAM depende de parser/heurísticas adicionais e validação por software de diagnóstico antes de ativação.
