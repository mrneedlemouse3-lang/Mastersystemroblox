# Referência técnica: Gearsystem upstream

## Projeto consultado

- Repositório: https://github.com/drhelius/Gearsystem
- Branch consultada: master
- Commit de referência consultado: ed987d13d329d9172fa24a2e42c336ad1496c348
- Linguagem do núcleo upstream: C++
- Licença declarada pelo repositório upstream: GNU GPL-3.0

Este documento fixa a referência técnica usada durante o desenvolvimento, para que futuras revisões possam comparar o mesmo snapshot e não dependam de uma branch que muda com o tempo.

## Arquivos úteis para o núcleo Z80

Os links abaixo apontam para o commit consultado:

- [Processor.h](https://github.com/drhelius/Gearsystem/blob/ed987d13d329d9172fa24a2e42c336ad1496c348/src/Processor.h): conjunto de registradores, estado de interrupções, HALT, prefixos e contratos de execução.
- [Processor.cpp](https://github.com/drhelius/Gearsystem/blob/ed987d13d329d9172fa24a2e42c336ad1496c348/src/Processor.cpp): reset, laço de execução, atendimento de INT/NMI e contabilização de T-states.
- [Processor_inline.h](https://github.com/drhelius/Gearsystem/blob/ed987d13d329d9172fa24a2e42c336ad1496c348/src/Processor_inline.h): helpers de registradores, pilha, flags e operações aritméticas/lógicas.
- [definitions.h](https://github.com/drhelius/Gearsystem/blob/ed987d13d329d9172fa24a2e42c336ad1496c348/src/definitions.h): máscaras dos oito bits do registrador F.
- [opcode_timing.h](https://github.com/drhelius/Gearsystem/blob/ed987d13d329d9172fa24a2e42c336ad1496c348/src/opcode_timing.h): tabelas de T-states por classe de opcode e condições de desvio.

## O que estamos aproveitando como referência

1. O estado do Z80 precisa incluir os pares AF, BC, DE e HL, seus pares alternativos, IX, IY, SP, PC, I e R, além de IFF1/IFF2, modo de interrupção e HALT.
2. A implementação deve separar a execução de instruções da contagem de T-states. Um opcode não pode ser considerado fiel apenas porque produz o valor final correto.
3. O registrador F usa as máscaras C=$01, N=$02, P/V=$04, X=$08, H=$10, Y=$20, Z=$40 e S=$80.
4. CP não grava o resultado em A; os bits não documentados X/Y dessa operação precisam de tratamento específico.
5. INC e DEC preservam o carry anterior, ao contrário das operações aritméticas que recalculam as flags.

## Implementação Luau própria neste repositório

Z80ALU.lua foi escrito como módulo Luau independente, sem copiar literalmente rotinas C++ do Gearsystem. Ele oferece helpers puros de 8 bits para ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC, DEC, DAA e rotações do acumulador. O chamador mantém os registradores e decide quando gravar o resultado.

A suíte Z80ALUTests.lua compara todos os pares de operandos de 8 bits, com carry 0 e 1 para soma/subtração, e verifica incremento/decremento e paridade. Esses testes são testes escritos e ainda precisam ser executados em Luau CLI ou Roblox Studio.

O módulo ainda não é uma CPU Z80: não decodifica opcodes, não administra os registradores, não executa ciclos de memória, não implementa prefixos, interrupções, HALT, comportamento Q ou temporização.

## Licenciamento e distribuição

O repositório Gearsystem declara GPL-3.0 e inclui o arquivo LICENSE. A consulta técnica não concede uma licença diferente daquela do upstream. Não copiar nem traduzir arquivos do upstream para este projeto sem registrar precisamente os arquivos de origem, manter os avisos de copyright e cumprir as condições da GPL-3.0 aplicáveis à redistribuição de versões modificadas.

A licença final do Gearsystem for Roblox ainda precisa ser decidida antes de distribuir uma versão pública. A compatibilidade com a plataforma Roblox e o modelo de distribuição da experiência devem ser avaliados antes de incorporar código derivado do upstream. Este documento é um registro técnico, não um parecer jurídico.


## Estado adicional da adaptação Luau

A implementação independente de Z80Registers.lua foi estruturada com os pares e o estado de interrupções separados do executor. O perfil de reset é documentado no módulo e nos testes; os métodos EX AF/EXX e o incremento de R foram testados por casos determinísticos.


## Executor Luau parcial

Z80CPU.lua é uma implementação nova em Luau que consome Z80Registers.lua, Z80ALU.lua e um objeto que implemente read/write de memória. O primeiro subconjunto implementa operações básicas de LD, ALU, INC/DEC, ADD HL,rr, saltos, chamadas/retornos, stack, RST, HALT, DI/EI e retorna o total agregado de T-states de cada instrução.

Na etapa inicial registrada neste trecho, a tabela de ciclos foi conferida conceitualmente com as tabelas do upstream, mas o executor ainda não realizava callbacks de cada M-cycle nem espera de barramento. Naquele estágio, CB/ED/DD/FD, DAA, blocos, I/O, interrupções e EI delay estavam pendentes. As atualizações posteriores deste documento registram as funcionalidades acrescentadas desde então; a suíte Z80CPUTests ainda precisa ser executada em Luau/Studio.



## Expansão adicional da ULA e do executor

A ULA Luau agora inclui DAA (ajuste decimal após operações BCD) e as rotações não prefixadas RLCA, RRCA, RLA e RRA. DAA usa N/H/C como entrada, recalcula H e paridade, e preserva N no caminho de subtração. As rotações do acumulador preservam S/Z/PV, limpam H/N, atualizam C e obtêm X/Y do novo A. Esses helpers são implementações independentes em Luau; não foram copiados de código-fonte C++ do upstream.

Z80ALUTests verifica as decisões de DAA para todos os 256 valores de A e oito combinações N/H/C, bem como as quatro rotações para todos os valores de A e ambos os estados de carry. Z80CPUTests contém exemplos integrados dos caminhos BCD de soma e subtração e das quatro instruções de rotação. Os testes permanecem não executados até haver um runtime Luau/Roblox Studio disponível.


## Atualização de implementação — barramento de I/O e CPU

A camada Luau agora inclui `IOPortBus.lua`, separada do barramento de memória. Ela oferece mapeamento de handlers por porta de 8 bits, conserva o endereço de I/O de 16 bits ao chamar os dispositivos e retorna um valor open-bus configurável (padrão $FF) para portas sem handler.

O executor Z80 foi conectado a esse contrato por um terceiro argumento opcional em `Z80CPU.new(memoryBus, initialState, ioBus)`. Foram adicionadas `IN A,(n)`, `OUT (n),A`, `IN r,(C)`, a forma sem registrador `IN (C)`, `OUT (C),r`, `OUT (C),0` e as instruções `IM 0/1/2`. Os ciclos agregados implementados são 11 T-states para IN/OUT imediatos, 12 para IN/OUT (C) e 8 para IM. Para IN r,(C), as flags S/Z/PV/X/Y derivam do byte lido, H/N são limpas e C é preservada; IN A,(n) não altera flags.

Nota histórica: quando este snapshot inicial de referência foi escrito, o mapa de portas ainda não tinha handlers concretos. O estado atual da branch já liga VDP, PSG SN76489, MemoryControl ($3E) e joypads digitais ao I/O bus; veja as seções mais recentes deste documento. Os testes continuam escritos/revisados estaticamente, ainda sem execução num runtime Luau nesta sessão.


## Referências de hardware VDP consultadas

- [SMS Power! — SMS Official Docs](https://www.smspower.org/Development/SMSOfficialDocs): arquitetura do VDP SMS, 16 KiB VRAM, 32-byte CRAM, onze registradores e portas $BE/$BF.
- [SMS Power! — Control Port](https://www.smspower.org/Development/ControlPort): protocolo de dois bytes, código/modo, endereço, read-ahead buffer, atualização do buffer em escrita, status flags e cancelamento da latch.
- [SMS Power! — VDP Registers](https://www.smspower.org/Development/VDPRegisters): mapa dos registradores Mode 4, bases das tabelas, bits de controle, scroll e características dos modelos SMS1/SMS2.

## VDP Luau — primeira fatia implementada

`VDP.lua` é uma implementação independente em Luau da interface CPU/VDP. Inclui 16 KiB de VRAM, 32 bytes de CRAM com dados limitados a seis bits, R0-R10, endereço e código de acesso, porta de dados com read-ahead buffer e porta de controle/status. A latch de comando é limpa por status read e data access; a primeira escrita de controle atualiza imediatamente o endereço baixo. Os modos de comando seguem a documentação SMS: VRAM read, VRAM write, register write e CRAM write. Escritas à porta de dados em qualquer modo não-CRAM gravam VRAM e atualizam o read buffer, de acordo com a descrição SMS Power Control Port.

O VDP mapeia as portas $BE/$BF em `IOPortBus` e a porta $7E para leitura do V-counter. O flag frame pending, o flag H-Line pending e os enables R1.IE0/R0.IE1 alimentam a linha INT de nível exposta por `isInterruptLineAsserted`. O método `advanceTStates` implementa contagem de scanline NTSC/PAL, VINT e HINT em posições de T-state arredondadas dentro da linha. O status bit7 identifica VINT (1) e HINT (0); leitura $BF limpa ambos os pedidos. `VDPTests.lua` cobre memória/portas, renderização e timing. Os testes foram escritos e revisados estaticamente; não foram executados em runtime nesta sessão.


A CPU também recebe uma linha INT de nível por `setInterruptLine(asserted, dataBusByte)`, distinta do pedido latched `requestInterrupt`. O VDP oferece `syncCPUInterrupt(cpu)` para refletir o estado frame-pending + R1.IE0 nessa linha, usando $FF (RST $38) como byte de barramento padrão SMS no modo IM 0. A sincronização é explícita e deve ser chamada pelo futuro scheduler do sistema após alterações de status/controle do VDP. A geração temporal automática de VBlank ainda está pendente.


## Referências técnicas e implementação do fundo Mode 4

Fontes consultadas para a renderização inicial:
- [SMS Power! — Modes](https://www.smspower.org/Development/Modes): Mode 4, resolução padrão 256×192, tilemap 32×28 e recursos de scroll.
- [SMS Power! — Tiles](https://www.smspower.org/Development/Tiles): tiles 8×8 em 4 bpp, 32 bytes por tile e disposição dos quatro planos de bits por linha.
- [SMS Power! — Tilemap](https://www.smspower.org/Development/Tilemap): estrutura little-endian dos atributos de tile, base da name table, H/V flip, palette, priority, H-scroll, V-scroll e locks de R0.
- [SMS Power! — VDP Registers](https://www.smspower.org/Development/VDPRegisters): base address da name table em R2 e controles de scroll/mode em R0/R8/R9.

`renderBackgroundLine(scanline)` produz índices de paleta de 0 a 31 e máscara de prioridade para uma linha de 256 pixels. `renderBackgroundFrame()` produz 192 linhas; a composição de sprites não faz parte desta fatia. O decodificador usa os 4 bytes de planos de cada linha de tile uma vez e reutiliza os oito pixels do segmento, reduzindo leituras repetidas de VRAM. `getPaletteRGB` expande cada canal de dois bits para oito bits. O scroll vertical de R9 é capturado por `beginFrame()`, e a renderização completa chama esse método automaticamente.

O escopo atual é exclusivamente o fundo do Mode 4 de 192 linhas. Modos 224/240, sprites, composição, varredura temporal, HBlank/VBlank automáticos e wait states ainda estão pendentes. Os novos testes de renderização foram escritos e revisados estaticamente, mas não executados em Luau/Roblox Studio nesta sessão.


## Mode 4 — renderização de sprites e composição

Referências de hardware consultadas:
- [SMS Power! — Sprites](https://www.smspower.org/Development/Sprites): SAT, duas tabelas, terminador Y=$D0, oito sprites por linha, 8×8/8×16, magnificação, sprite shift, prioridade de tabela e colisão.
- [SMS Power! — SMS Official Docs](https://www.smspower.org/Development/SMSOfficialDocs): registradores, VRAM e portas VDP.
- [SMS Power! — VDP Registers](https://www.smspower.org/Development/VDPRegisters): R0, R1, R5 e R6.
- [SMS Power! — Tiles](https://www.smspower.org/Development/Tiles): padrão 8×8 em quatro planos.

O modelo de sprites em `VDP.lua` avalia 64 entradas SAT, interrompe na entrada terminadora $D0 e seleciona até oito sprites intersectando a linha. R5 seleciona a SAT, R6 seleciona a metade da VRAM dos padrões, R1 define 8×8/8×16 e zoom e R0 controla shift. Pixels de sprite são índices de paleta 17–31; zero é transparente. A composição percorre o fundo e sobrepõe sprites, exceto onde um pixel não-zero de fundo possui a prioridade definida no tilemap. O status registra overflow e colisão. Os testes incluem SAT, limite de linha, zoom, 8×16, shift, transparência, colisão, prioridade e composição.

O escopo permanece sem ciclo de hardware: seleção de sprite e composição são calculadas por linha, mas o timing real de avaliação, HBlank/VBlank, IRQ horizontal e wait states não estão implementados. Os testes de renderização/sprites foram escritos e revisados estaticamente, mas não executados em Luau/Roblox Studio nesta sessão.


## Diferenças de revisão do VDP: sprite magnification

A documentação e comentários técnicos consultados descrevem variações de hardware: em SMS1, com o bit de magnificação ligado, apenas os quatro primeiros sprites do buffer por scanline são ampliados horizontalmente, embora todos sejam ampliados verticalmente; SMS2 e Game Gear ampliam todos os oito sprites em ambas as dimensões. O construtor `VDP.new({hardwareProfile = "sms1" | "sms2"})` modela essa diferença, com SMS2 como perfil padrão. Esta escolha é explícita, não uma afirmação de que todos os modelos SMS compartilham o mesmo comportamento.

O bit R0.5 mascara a saída visual da coluna esquerda também para sprites; a avaliação e o contador de overflow continuam ativos quando o display está desabilitado, enquanto colisão não é gerada com a saída desabilitada. Referências: [Bumbershoot Software — Mode 4 on the Mark III](https://bumbershootsoft.wordpress.com/2025/11/15/sega-master-system-part-2-mode-4-on-the-mark-iii/) e [SMS Power! — Sprites](https://www.smspower.org/Development/Sprites). Esses detalhes ainda precisam de validação contra ROMs de teste de hardware e VDPTest no runtime.


Os testes acrescentados também cobrem R6 escolhendo a janela de padrões de sprite em $0000/$2000, máscara de sprite em R0.5, overflow com display desligado (sem colisão), o nono sprite rejeitado sem gerar colisão, pixels opacos em posições distintas e sprites totalmente fora da borda direita. Essa cobertura representa regras lógicas de pixel/linha; ainda não verifica o instante exato de HCounter em que esses flags são acionados.


## Relógio de scanlines, VINT/HINT e VCounter

Fontes de medição e documentação:
- [SMS Power! — SMS Display Timing](https://www.smspower.org/forums/8161-SMSDisplayTiming): 228 T-states por linha NTSC, 262 linhas por quadro, VINT em ~607 master clocks dentro da scanline 192 e HINT em ~608 master clocks na linha selecionada.
- [SMS Power! — SMS VDP Test](https://github.com/FluBBaOfWard/SmsVdpTest): testes separados para VINT/VINT flag e HINT na dimensão VCount e HCount.
- [Sega Mark III Hardware Reference Manual, Reg. 10 e CPU INT](https://www.shadow-eclipse.net/tipus_manuals/consoles/sega/Sega%20Master%20System%203%20Manual.pdf): 228 T-states por linha implícitos em 684 master clocks, 262 scanlines NTSC, HINT habilitada em R0 bit4, VINT em R1 bit5, status bit7 distingue VINT/HINT e R10 $C0–$FF não gera raster IRQ.
- [SMS Power! — Scanline Counter](https://www.smspower.org/Development/ScanlineCounter): sequência VCounter para NTSC/PAL no modo 256×192.
- [SMS Power! — SMS Official Docs](https://www.smspower.org/Development/SMSOfficialDocs): PAL com 313 scanlines e leitura do V-counter pela porta $7E.

`VDP:advanceTStates` utiliza 228 T-states × 262 linhas para NTSC e 230 × 313 para PAL. Para uma linha de 192 pixels, usa VCounter wrap NTSC $DA/$D5 e PAL $F2/$BA. A porta $7E agora está mapeada ao VCounter (captura do light gun ainda pendente).

VINT é modelada a 202 T-states no interior da scanline 192 (607 master clocks/3, arredondado); HINT usa 203 T-states na linha (608/3, arredondado). O contador R10 decrementa no evento HINT ao longo das linhas 0–192; underflow nas linhas ativas gera line pending, e underflow na primeira linha VBlank é suprimido, coerente com a faixa R10 $C0–$FF desabilitada. A linha INT combina VINT + R1.IE0 e HINT + R0.IE1; bit7 do status indica origem VINT quando setado e HINT quando limpo. Ler $BF limpa ambos.

As fases em T-states são aproximações arredondadas das medidas de master clock e também são usadas para PAL por enquanto; não representam HCounter exato. A CPU sincroniza a linha INT ao fim de cada `advanceTStates` e ainda não atende interrupções dentro de M-cycles; wait states e sincronização por instrução continuam sendo próximos trabalhos.


A correção recente de backdrop também foi registrada: o índice da cor de borda/backdrop vem dos quatro bits baixos de R7 e usa a segunda paleta CRAM; R8 é exclusivamente o scroll horizontal e não altera o backdrop.


## Orquestrador de console Luau

`Machine.lua` liga a RAM de sistema, mapper Sega padrão, barramento de memória, barramento I/O, VDP e Z80CPU numa instância. O construtor recebe ROM como vetor de bytes e opções de região NTSC/PAL, perfil SMS1/SMS2, fill de RAM, valor open-bus e estado inicial Z80. `step()` executa uma instrução Z80 inteira, avança VDP pelo mesmo número de T-states e sincroniza sua linha INT; `runFor()` repete até o orçamento de ciclos; `reset()` restaura estado dos componentes preservando o wiring I/O; `getVideoFrame()` retorna pixels como índices de paleta e máscara de prioridade.

`MachineTests.lua` cobre a escrita CPU→VDP/PSG, igualdade dos clocks, reset, opções PAL/SMS1, VINT para a entrada INT do Z80, shape do frame, joypads e gating pelo registro $3E. A arquitetura é integrada no nível de instruções, não a nível M-cycle: eventos VDP/PSG durante uma instrução completa são avançados após o retorno do CPU. Não existe ainda ROM file loader nem apresentação via EditableImage/áudio Roblox.

## Referências de áudio e controles do Master System

Fontes técnicas consultadas:
- [SMS Power! — SN76489](https://www.smspower.org/Development/SN76489): clock de entrada 3.579.545 Hz (NTSC) / 3.546.893 Hz (PAL), divisor interno /16, fórmula de frequência, latch/data, registradores e volumes.
- [SMS Power! — SN76489, seção de ruído](https://www.smspower.org/Development/SN76489#NoiseChannel): ruído com divisores 0x10/0x20/0x40 ou clock do terceiro tom, LFSR de 16 bits nos modelos SMS, taps 0 e 3 ($0009) para ruído branco e realimentação do bit 0 para ruído periódico.
- [SMS Power! — SMS Official Docs](https://www.smspower.org/Development/SMSOfficialDocs): porta $7F para escrita PSG; $3F para controle de direção/níveis das linhas; $DC/$DD para leitura de controles.
- [SMS Power! — Peripheral Ports](https://www.smspower.org/Development/PeripheralPorts): bits ativos-baixos, atribuição dos botões, comportamento de TH/TR e faixas espelhadas de $3F, $DC e $DD.

### Modelo SN76489 em Luau

`PSG.lua` é um modelo independente em Luau, conectado ao espaço I/O pela escrita em $7F. Os quatro canais possuem registradores de atenuação de quatro bits; os três canais de tom usam divisores de dez bits. O modo SMS tratado aqui força nível positivo quando o divisor de tom é 0 ou 1; divisores de 2 a 1023 geram onda quadrada na frequência nominal `clock/(32 × divisor)`. Isso também permite que software use o estado de nível constante em técnicas de reprodução de amostras.

O protocolo de escrita é `%1cctdddd` para latch/dado e `%0-DDDDDD` para bytes de continuação. O byte de continuação não troca o registrador selecionado. A escrita atualiza imediatamente o valor de frequência ou de volume, e a escrita do controle de ruído reinicializa o LFSR. O canal de ruído usa a seleção de taxa fixa ou transições de subida do terceiro tom; o LFSR SMS tem 16 bits, seed `$8000`, shift para a direita, realimentação XOR dos bits 0 e 3 em bit 15 no ruído branco e realimentação de bit 0 no modo periódico.

A tabela de atenuação digital usa razões lineares calculadas para degraus ideais de 2 dB, com o valor $F silenciado. Essa é uma aproximação do mixer: não modela a resposta DC/AC, leakage, clipping do estágio de saída ou diferenças analógicas SMS1/SMS2 documentadas. A região da máquina seleciona 3.579.545 Hz NTSC ou 3.546.893 Hz PAL para o divisor e o relógio de amostragem.

`PSG:advanceTStates()` converte os T-states em clocks internos /16. Quando `sampleRate` é diferente de zero, as amostras mono normalizadas são produzidas com temporização derivada do clock e guardadas em buffer circular limitado; `drainSamples()` retira o PCM. O buffer não depende de `Sound`, `AudioPlayer` ou outras APIs Roblox. O scheduler atual avança o PSG após cada instrução Z80 completa; a posição exata de um write na janela I/O ainda não está alinhada ao M-cycle.

### Portas de controles em Luau

`ControllerPorts.lua` fornece o estado digital de P1/P2, lido pela CPU em $DC/$DD. As entradas de joypad são ativas-baixas: 1 indica botão solto e 0 indica pressionado. P1 ocupa os seis bits baixos de $DC; as direções Up/Down de P2 usam os dois bits altos de $DC e Left/Right/Button1/Button2 de P2 usam os quatro bits baixos de $DD. RESET e CONT ficam altos no perfil de joypad comum.

O registrador $3F armazena direções e níveis de saída para TR/TH. A implementação expõe TH como input (pull-up) ou output (nível selecionado) e instala os espelhos padrão: $3F em portas ímpares $01–$3F, $DC em portas pares $C0–$FE e $DD em portas ímpares $C1–$FF. TR ainda não é modelado como um fio independente, e Light Phaser, Sports Pad, reset físico e captura de posição do feixe não estão implementados.

### Integração e cobertura

`Machine.lua` instancia o PSG e os controles em cada máquina independente. `Machine:step()` avança o PSG pelo total agregado de T-states da instrução; a entrada externa pode usar `Machine:setControllerButton(player, button, pressed)`. `Machine.new(..., {sampleRate = 44100})` habilita captura PCM; `Machine:drainAudioSamples()` retira os valores. As portas não introduzem dependência do núcleo em serviços Roblox.

`PSGTests.lua` verifica latch/data, volume, tom, ruído/LFSR, clocks NTSC/PAL, mixer, captura PCM e buffer limitado. `ControllerPortsTests.lua` verifica bits ativos-baixos, P1/P2, espelhos e linhas TH. `MachineTests.lua` testa CPU OUT→PSG, leitura de joystick pela porta/mirror e captura PCM. Esses testes foram adicionados, mas ainda não executados num runtime Luau/Roblox Studio nesta sessão.

Os detalhes do SN76489 variam entre componentes integrados/discretos e saídas analógicas de revisão. O modelo não deve ser considerado fiel em amplitude/forma de onda até ser comparado com ROMs de diagnóstico e hardware ou uma referência de emulação validada. Fontes primárias: SMS Power SN76489 e SMS Official Docs; o mapa de portas é complementado pela página Peripheral Ports.

## Port $3E — memória e seleção de slots

Referências consultadas:
- [SMS Power! — SMS Official Docs, Memory Enables](https://www.smspower.org/Development/SMSOfficialDocs): bit 2 controla habilitação do joystick; bit 3 BIOS ROM; bit 4 RAM interna; bits 5/6 card/cartucho; bit 7 expansão. Os bits de habilitação são ativos-baixos.
- [SMS Power! — Port $3E](https://www.smspower.org/Development/Port3E): descrição do arbitro de slots, BIOS, cartucho, card, expansão e RAM; bit 2 pode desabilitar o chip de I/O no hardware compatível.
- [SMS Power! — Memory Map](https://www.smspower.org/Development/MemoryMap) e [RAM](https://www.smspower.org/Development/RAM): janelas cartucho $0000-$BFFF, RAM de sistema $C000-$DFFF espelhada em $E000-$FFFF e comportamento dos registradores de mapper no espelho RAM.
- [Gearsystem upstream — smstech.md](https://github.com/drhelius/Gearsystem/blob/master/skills/gearsystem-debugging/references/smstech.md): observa que alguns jogos iniciam com `$3E=$AB` após o BIOS selecionar cartucho; esse valor habilita cartucho, RAM e chip de controles, desabilitando BIOS/card/expansão.

`MemoryControl.lua` modela o registro com máscaras ativas-baixas e espelhos de escrita nas portas pares $00-$3E. A máquina sem BIOS começa em `$AB` para que PC=$0000 acesse diretamente a ROM fornecida e a RAM interna esteja disponível. Essa é uma decisão de inicialização do emulador inspirada no estado comum pós-BIOS, não uma imitação do estado físico de power-on. `Machine.new` permite substituir esse estado por `memoryControlValue` e `reset()` o restaura.

`Bus.lua` recebe a referência do `MemoryControl`: bit 6 alto impede a resposta do cartucho e retorna $FF na janela $0000-$BFFF; bit 4 alto deixa a RAM interna indisponível para leituras e escritas em $C000-$FFFF. Quando o cartucho está desabilitado, writes nos endereços de mapper ainda podem permanecer no espelho RAM se a RAM interna estiver habilitada, mas não alteram os registradores do cartucho. Quando RAM está desabilitada, writes de RAM não são armazenados; writes do mapper continuam possíveis se o cartucho estiver habilitado.

O bit 2 controla somente a interface de controles neste perfil: desabilita leituras $DC/$DD e writes $3F. VDP e PSG continuam separados nas suas portas $BE/$BF/$7E e $7F. BIOS, card e expansão não possuem dispositivos montados. O cartucho Sega tem SRAM opcional de 8/16/32 KiB nos overlays documentados na seção seguinte, com tamanho fornecido pelo chamador; ainda não há detecção automática por header nem persistência entre sessões. As flags de slot são expostas em snapshot, mas apenas cartucho Sega, RAM interna, SRAM configurada e controles digitais possuem gating/roteamento nesta camada.

`MemoryControlTests.lua`, `BusTests.lua`, `ControllerPortsTests.lua` e `MachineTests.lua` foram ampliados para verificar bits ativos-baixos, mirror de portas, bloqueio independente de cartucho/RAM/controles e reset. Estes testes foram escritos e revisados, mas ainda não executados em runtime Luau/Roblox Studio nesta sessão.

## Sega mapper — SRAM de cartucho

Fontes técnicas:
- [SMS Power! — Mappers, seção RAM mapping](https://www.smspower.org/Development/Mappers#RAMMapping): `$FFFC` bit 3 habilita SRAM em `$8000-$BFFF`; bit 2 seleciona o banco; bit 4 expõe SRAM em `$C000-$FFFF`. Para evitar contenção, a RAM interna deve ser desabilitada pelo port `$3E`. SRAMs menores que 32 KiB costumam ser espelhadas para completar a janela de 16 KiB.
- [SMS Power! — SMSReader Overview](https://www.smspower.org/Development/SMSReader-Overview): os valores `$08` e `$0C` selecionam banco de SRAM 0/1 no slot 2.
- [SMS Power! — discussão técnica sobre SRAM 32 KiB](https://www.smspower.org/forums/14800-EmulatorSupportFor16KROM32KRAMCartridge): a seleção de banco de SRAM aplica-se ao slot 2; para o overlay `$C000-$FFFF`, usa-se a primeira metade, e a RAM interna deve estar desabilitada.
- [SMS Power! — Memory Map](https://www.smspower.org/Development/MemoryMap): slots de 16 KiB, RAM de sistema e espelho, registradores `$FFFC-$FFFF` sobre o espelho.

`SegaMapper.lua` agora aceita SRAM opcional de 8, 16 ou 32 KiB. O bit 3 de `$FFFC` ativa o overlay em `$8000-$BFFF`, o bit 2 seleciona a página de 16 KiB no slot 2 quando há 32 KiB, e o bit 4 ativa a janela `$C000-$FFFF`. Na janela C, não há seleção de banco por bit 2: o modelo usa o primeiro segmento de 16 KiB. Uma SRAM de 8 KiB se repete para preencher 16 KiB; o tamanho zero mantém ROM-only.

Para o overlay `$C000-$FFFF`, é necessário definir bit 4 de I/O `$3E` para 1 (desabilitar a RAM interna) antes de habilitar bit 4 de `$FFFC`. No estado seguro de execução direta com RAM interna desligada, `$3E=$BB` mantém cartucho/controles ligados. O bus dá precedência ao SRAM mapeado e suprime escrita paralela em `Memory` nesse endereço; isto evita que o estado interno Luau se comporte como duas RAMs simultâneas, mas a compatibilidade do hardware real exige que o software desligue a RAM interna como indicado.

`SegaMapper:reset()` restaura o mapeamento ROM padrão e limpa `$FFFC`, mas preserva o array de SRAM durante a vida da instância. `Machine:reset()` reinicializa RAM interna e registro de controle, porém mantém os dados de SRAM. Não há ainda persistência via DataStore/arquivo Roblox, detecção automática de tamanho por header ou suporte a mappers Codemasters.

A função de controle `$FFFC` bits 7 (ROM write enable) e 1–0 (bank shift) ainda não está implementada; o suporte de SRAM cobre os caminhos mais comuns documentados. Como o `$FFFC` tem particularidades entre revisões do mapper, deve-se validar com ROMs de diagnóstico e hardware/ref emulador antes de alegar compatibilidade universal.

## CPU Z80 — prefixos CB e ED

Referências técnicas consultadas:
- [Zilog Z80 CPU User Manual, UM0080](https://www.zilog.com/docs/z80/um0080.pdf): instruções documentadas, codificação, efeitos de registradores e flags, temporização em T-states e descrição do barramento I/O. As páginas das instruções de bloco INI/INIR descrevem B como contador, os sinais usados para formar o endereço completo da porta e a repetição de 21 T-states até a última iteração de 16 T-states.
- [Zilog Z80 CPU Technical Manual (1977)](https://www.homecomputermuseum.nl/wp-content/uploads/2025/02/Z80_CPU_Zilog_Technical_Manual_1977.pdf): tabelas oficiais de instruções de entrada/saída, incluindo os opcodes e nomes das famílias INI/INIR/IND/INDR e OUTI/OTIR/OUTD/OTDR.
- [The Undocumented Z80 Documented](https://www.msxarchive.nl/pub/msx/docs/datasheets/z80-documented.pdf): comportamento das flags não documentadas nos CB e ED, inclusive X/Y em BIT e as fórmulas de flags de I/O em bloco.
- [Z80: The Last Secrets — FOSDEM 2022](https://archive.fosdem.org/2022/schedule/event/z80/attachments/slides/5207/export/events/attachments/z80/slides/5207/z80_last_secrets.pdf): detalhes de MEMPTR/WZ para operações de bloco e I/O.

### Prefixo CB

`Z80CPU.lua` decodifica os 256 opcodes CB em quatro grupos: oito rotações/deslocamentos (RLC/RRC/RL/RR/SLA/SRA/SLL/SRL), BIT, RES e SET, sobre B,C,D,E,H,L,(HL),A. O grupo inclui SLL, um opcode não documentado em Zilog, para reproduzir o comportamento NMOS comum; variações de clones CMOS ainda precisam de perfis específicos. Os ciclos agregados são 8 T para operandos em registrador, 12 T para BIT (HL) e 15 T para operações que leem-modificam-escrevem (HL). BIT preserva carry, define H, limpa N, espelha Z em P/V quando o bit é zero e define S apenas para BIT 7 quando o bit testado está ligado. Em BIT n,(HL), X/Y são copiados dos bits 11 e 13 do MEMPTR/WZ preexistente, não do byte alto de HL; em BIT n,(IX+d)/(IY+d), o endereço efetivo é carregado em MEMPTR e fornece esses bits. O executor agora diferencia os dois casos.

### Prefixo ED implementado

A tabela de ED decodifica os 256 valores secundários para o perfil NMOS: ADC/SBC HL,rr; LD (nn),rr e LD rr,(nn); aliases de NEG; RETN/RETI; LD I,A, LD R,A, LD A,I e LD A,R; RRD/RLD; IN/OUT (C); IM 0/1/2 e seus aliases; e as famílias de bloco LDI/LDD/LDIR/LDDR, CPI/CPD/CPIR/CPDR, INI/IND/INIR/INDR e OUTI/OUTD/OTIR/OTDR. Códigos ED reservados que não correspondem a essas instruções são NOPs de dois bytes (8 T-states), em vez de dispararem erro.

As operações de transferência decrementam BC e movem HL/DE na direção indicada. As formas repetidas voltam ao prefixo ED enquanto BC não chega a zero, custando 21 T por repetição e 16 T na última iteração. LDI/LDD não atualizam WZ; cada iteração repetida de LDIR/LDDR atualiza WZ para PC+1, e a iteração final deixa o latch inalterado. Comparações CPI/CPD decrementam BC e ajustam HL; CPIR/CPDR repetem quando BC ainda não é zero e a comparação não encontrou igualdade, atualizando WZ para PC+1 durante a repetição e aplicando a regra CPI/CPD na iteração final. Nas instruções de entrada em bloco, INI/IND amostram a porta usando o BC antes de decrementar B; o decremento ocorre depois que o byte foi lido. Nas instruções de saída, OUTI/OUTD leem primeiro (HL), decrementam B e só então usam o novo B no byte alto do endereço de porta, mantendo C nos oito bits baixos. Portanto, a primeira INI/IND usa o BC original, enquanto a primeira OUTI/OUTD usa o BC com B decrementado; nas repetições, cada iteração aplica a mesma ordem.

Os registros MEMPTR/WZ têm regras específicas: INI/IND deixam WZ em BC original +1/-1; OUTI/OUTD usam BC depois do decremento de B +1/-1. CPIR/CPDR que repetem deixam WZ relativo ao PC retomado; as variantes que terminam preservam a regra de CPI/CPD. Essas regras foram adicionadas à implementação, mas ainda dependem de diagnóstico e comparação com uma implementação de referência. O executor ainda agrupa cada instrução ou repetição completa em um único `step()`; o comportamento M-cycle, a interrupção aceita entre iterações e a precisão temporal de cada ciclo estão pendentes.

### Testes e limites

`Z80ALUTests.lua` percorre os 256 valores e ambos os estados de carry para cada operação de rotate/shift CB, todos os bits BIT e helpers RES/SET. `Z80CPUTests.lua` percorre os 256 opcodes CB e verifica valores, flags, PC, R e ciclos; também inclui varredura de DDCB/FDCB e casos para ADC/SBC HL, cargas de pares, NEG, RETN/RETI, I/R, RRD/RLD, LDIR/LDD/LDDR, CPIR/CPDR, INI/INIR/IND/INDR e OUTI/OUTD/OTIR/OTDR. Os casos de I/O em bloco distinguem o BC original nas entradas do B já decrementado nas saídas. Os testes são escritos, mas ainda não executados num runtime Luau/Roblox Studio nesta sessão.

Os prefixos DD/FD possuem apenas a primeira fatia IX/IY documentada na seção seguinte; ainda faltam opcodes indexados e operações M-cycle, que são lacunas críticas para compatibilidade com jogos reais. O mapa ED possui caminhos definidos para os 256 bytes secundários no perfil NMOS, mas precisa de validação por diagnóstico, assim como CB, MEMPTR, timing e comportamento dos clones.


### Mapa ED completo no perfil NMOS

O manual oficial documenta as instruções ED publicadas, mas há duplicatas e faixas reservadas não documentadas. A referência The Undocumented Z80 Documented enumera os aliases (NEG, RETN, IM0/1/2, IN (C), OUT (C),0 e NOP) e especifica que os bytes não listados não alteram o estado além de consumirem o prefixo e o opcode, como dois NOPs. O código agora implementa os aliases IM1 em ED56/ED76 e IM2 em ED5E/ED7E, além dos quatro aliases IM0. Qualquer byte ED restante que não seja uma instrução já decodificada retorna oito T-states, avançando PC/R como dois M1 fetches.

Fontes:
- [The Undocumented Z80 Documented — seção 3.4, ED Prefix](https://www.z80.info/zip/z80-documented.pdf#page=12): duplicatas de instruções ED e regra de NOP de dois bytes para encodings não listados.
- [ZOT — ED-Prefixed Decoding](https://github.com/antirez/ZOT/blob/main/z80-specs/z80_reference.md): resumo da seleção IM 0/1/2 e da regra "all other ED opcodes: NOP".

Z80CPUTests.lua verifica os aliases IM0/IM1/IM2 e percorre as faixas reservadas 00–3F, 80–9F, A4–A7, AC–AF, B4–B7, BC–BF e C0–FF. Há também um smoke-sweep de todos os 256 bytes ED para detectar caminhos não decodificados. O teste é estático nesta sessão; ainda não foi executado em Luau/Roblox Studio.

## CPU Z80 — indexação DD/FD (IX/IY)

Referências de hardware consultadas:
- [Zilog Z80 CPU User Manual, UM008011-0816](https://www.zilog.com/docs/z80/um0080.pdf): descrição oficial das instruções de IX/IY, index addressing, cargas para `(IX+d)/(IY+d)`, pilha, `EX (SP),IX/IY`, `JP (IX/IY)`, instruções DDCB/FDCB e tabelas de M-cycles/T-states. O manual indica 14 T para `LD IX,nn`, 19 T para `LD (IY+d),r`, 20 T para `BIT b,(IX+d)` e 23 T para `RLC (IX+d)`.
- [Zilog Z80 CPU User Manual — página de `LD IX,nn`](https://www.zilog.com/docs/z80/z80cpu_um.pdf#page=121): formato DD 21 nn e 14 T-states.
- [Zilog Z80 CPU User Manual — página de `EX (SP),IX`](https://www.zilog.com/docs/z80/um0080.pdf#page=142): troca com pilha e 23 T-states.
- [The Undocumented Z80 Documented](https://datasheets.chipdb.org/Zilog/Z80/z80-documented-0.90.pdf): descreve o efeito geral de DD/FD sobre HL/H/L, exceções para `EX DE,HL`/`EXX`, e as formas não documentadas IXH/IXL/IYH/IYL e cópias de resultado das instruções DDCB/FDCB.

### Implementação atual em Luau

`Z80CPU.lua` agora decodifica uma primeira fatia dos prefixos DD e FD:
- `LD IX/IY,nn`; `INC/DEC IX/IY`; `ADD IX/IY,BC/DE/IX|IY/SP`.
- `LD (nn),IX/IY` e `LD IX/IY,(nn)`.
- `IXH`, `IXL`, `IYH` e `IYL` em operações de registrador de 8 bits, incluindo LD, INC/DEC e ALU.
- `LD r,(IX+d)/(IY+d)`, `LD (IX+d)/(IY+d),r`, `LD (IX+d)/(IY+d),n`, ALU com memória indexada e INC/DEC de memória indexada.
- `PUSH/POP IX/IY`, `EX (SP),IX/IY`, `JP (IX/IY)` e `LD SP,IX/IY`.
- `DDCB/FDCB` com RLC/RRC/RL/RR/SLA/SRA/SLL/SRL, BIT, RES e SET em `(IX+d)/(IY+d)`. O resultado de operações modificadoras também é copiado para o registrador indicado nos três bits baixos; esta forma com cópia de registrador é uma extensão não documentada do Z80 NMOS.
- Prefixos DD/FD repetidos usam o último índice. Prefixo DD/FD antes de ED é ignorado para a decodificação ED, mas acrescenta seu M1 aos ciclos. `EX DE,HL`, `EXX` e opcodes que não usam HL seguem a operação sem indexação, com custo adicional do prefixo.

Os deslocamentos são inteiros de 8 bits com sinal, e o byte de deslocamento precede o imediato em `LD (IX+d),n`. Quando uma instrução usa `(IX+d)/(IY+d)` em um dos operandos e H/L no outro, H/L comuns são usados; IXH/IXL ou IYH/IYL só substituem H/L nas formas de registrador sem memória indexada. O decoder atual agrupa o acesso no T-state agregado, sem modelar o M-cycle interno que calcula o endereço efetivo.

### Cobertura de teste e limites

`Z80CPUTests.lua` adiciona casos para LD IX/IY,nn, INC/DEC de pares e bytes altos/baixos, ADD IX/IY,rr, cargas absolutas, deslocamentos positivos e negativos, LD indexado com imediato, operações ALU/memória, regras H/L quando `(IX+d)` participa, PUSH/POP, EX (SP),IX, LD SP,IY, DDCB/FDCB, cópia opcional para registrador, prefixos repetidos e DD ignorado antes de ED/opcodes base. Também percorre os 256 bytes finais de DDCB e os 256 de FDCB para verificar decode, flags, PC, R, WZ, resultados em memória/registrador e ciclos agregados. A suíte também percorre os 256 bytes secundários ED, confirmando que instruções, aliases e NOPs reservados chegam a um caminho de execução definido.

Esta ainda não é uma implementação completa dos prefixos DD/FD. Algumas instruções e aliases, detalhes de MEMPTR/WZ, flags e diferenças de silício ainda exigem diagnóstico. Os códigos DDCB/FDCB com cópia adicional de registrador e o comportamento IXH/IXL devem ser comparados com o perfil NMOS pretendido; não se deve generalizar automaticamente para todos os clones Z80. Os tempos codificados para as instruções indexadas são somas agregadas de T-states, não fases de barramento em M-cycle.

Os testes foram escritos e revisados estaticamente, mas ainda não executados: esta sessão não possui runtime Luau ou Roblox Studio disponível. A validação seguinte deve usar uma suite independente de opcodes Z80, incluindo flags, ciclos, MEMPTR, prefixos repetidos e wrap de endereço, antes de qualquer afirmação de compatibilidade com jogos reais.

### Ordem de endereço de porta nas operações de bloco — correção Zilog

A descrição oficial das instruções de bloco do Zilog Z80 especifica uma ordem diferente para entrada e saída. Em INI/IND/INIR/INDR, o valor original de B está nas linhas A8–A15 durante a leitura da porta; B é decrementado após a leitura e antes de atualizar o ponteiro/counter. Já em OUTI/OUTD/OTIR/OTDR, a CPU primeiro lê a memória, decrementa B e usa o B decrementado nas linhas A8–A15 durante a escrita na porta. C fornece as linhas A0–A7 em ambos os casos.

Fontes consultadas: [Zilog Z80 CPU User Manual, seção INI/INIR/IND/INDR](https://www.zilog.com/docs/z80/um0080.pdf) e [seção OUTI/OTIR/OUTD/OTDR](https://www.zilog.com/docs/z80/um0080.pdf). As páginas foram verificadas por captura das instruções correspondentes. O código e os testes agora aplicam B original nas leituras IN e B decrementado nas escritas OUT. As verificações de INI/INIR/IND/INDR esperam os endereços com BC anterior à redução; OUTI/OUTD/OTIR/OTDR esperam o endereço alto com B já reduzido. A precisão dos demais sinais e do instante M-cycle permanece pendente.

### Instrução base EX (SP),HL

O Zilog Z80 CPU User Manual, seção `EX (SP),HL` (página impressa 127 do manual UM008011-0816), especifica a troca de H com `(SP+1)` e L com `(SP)`, preservando o próprio SP e as flags. O tempo é 19 T-states em cinco M-cycles. A implementação base foi adicionada ao executor: lê o word little-endian da pilha, grava HL antigo nos mesmos endereços, move o word lido para HL e atualiza WZ/MEMPTR com o novo valor de HL. `Z80CPUTests.lua` verifica bytes, SP, flags, WZ e tempo agregado.

Fonte: [Zilog Z80 CPU User Manual, EX (SP),HL](https://www.zilog.com/docs/z80/um0080.pdf#page=141). Captura verificada: `turn256715view0`.


## Z80 WZ/MEMPTR — regras de engenharia reversa

O Z80 possui um latch interno de 16 bits conhecido como MEMPTR (também chamado WZ), ausente do conjunto de registradores programáveis. A documentação oficial Zilog não descreve diretamente esse latch. O comportamento foi descoberto por testes que exploram a influência dos bits 11 e 13 do latch sobre X/Y em BIT n,(HL). A wiki redcode/Z80 registra o histórico da descoberta e as regras observadas em hardware; a apresentação FOSDEM 2022 de Anisse Astier transcreve a tabela memptr_eng.txt e registra diferenças entre implementações Zilog, NEC e BM1 soviético.

Fontes de pesquisa:
- [Z80: The Last Secrets — FOSDEM 2022, slide 17/29](https://archive.fosdem.org/2022/schedule/event/z80/attachments/slides/5207/export/events/attachments/z80/slides/5207/z80_last_secrets.pdf#page=17): tabela de WZ/MEMPTR para loads, stores, saltos, I/O e instruções de bloco.
- [redcode/Z80 Wiki — MEMPTR](https://github.com/redcode/Z80/wiki/MEMPTR): histórico de testes em hardware e tabela de atualização, com revisão de 30 de novembro de 2026.
- [ZOT — Z80 CPU Comprehensive Reference, seção MEMPTR/WZ e test suites](https://github.com/antirez/ZOT/blob/main/z80-specs/z80_reference.md): visão geral das famílias de instruções e suites de validação independentes.

Regras assumidas no perfil NMOS Zilog desta implementação:
- BIT n,(HL) preserva o MEMPTR anterior; suas flags X/Y refletem bits 11/13 desse latch. BIT n,(IX+d)/(IY+d) atualiza MEMPTR com o endereço efetivo antes de derivar X/Y. BIT em registrador usa o próprio valor.
- Loads de A via BC/DE/nn usam endereço+1. Stores de A via BC/DE/nn formam o latch com A no byte alto e (endereço+1) no byte baixo. Loads/stores de pares por nn usam nn+1.
- EX (SP),HL/IX/IY usa o novo par lido da pilha; ADD/ADC/SBC HL/IX/IY usam o valor pré-operação do par de destino +1; RLD/RRD usam HL+1.
- JP/CALL absolutos e condicionais carregam o destino em WZ, inclusive quando a condição falha. JR/DJNZ/RET/RETI/RETN/RST atualizam WZ apenas quando o fluxo de fato é transferido. JP (HL/IX/IY) não altera o latch.
- IN A,(n) deriva o endereço de A antes da leitura e soma 1; OUT (n),A preserva A no byte alto e incrementa só o byte baixo. IN/OUT (C) usam BC+1.
- LDI/LDD não alteram WZ. Cada repetição de LDIR/LDDR atualiza para PC+1 e a última iteração deixa o latch inalterado. CPI/CPD incrementam/decrementam o latch anterior; CPIR/CPDR que repetem usam PC+1, e a iteração final aplica CPI/CPD.
- INI/IND usam BC antes do decremento de B para WZ ±1. INIR/INDR mantêm essa regra a cada iteração. OUTI/OUTD usam BC depois do decremento de B para WZ ±1; OTIR/OTDR repetem a mesma regra.

O código e Z80CPUTests.lua agora verificam a separação entre BIT (HL) e BIT indexado, LDIR/LDDR repetidos e finais, CPI/CPD e CPIR/CPDR, e MEMPTR de entrada/saída em bloco. Isso é uma implementação de uma referência NMOS, não uma afirmação de uniformidade entre todos os fabricantes. A validação final deve executar z80memptr da suite z80test e comparar em pelo menos um Zilog NMOS conhecido; os testes Luau atuais foram apenas escritos/revistos estaticamente.


## Q latch — flags não documentadas de SCF/CCF

Q é um latch interno inferido a partir do comportamento do Z80 NMOS; não é um registrador programável exposto ao software. Para o perfil Zilog NMOS, a referência de flags usa X/Y = ((Q XOR F) OR A) AND $28 ao executar SCF/CCF. Q recebe o valor de F após uma instrução que escreve explicitamente o registrador de flags; fica em zero depois de instruções que não escrevem F. POP AF e EX AF,AF' movem valores entre registradores, mas não contam como escritas da ULA e deixam Q em zero.

Há uma exceção observada para prefixos: DD/FD antes de SCF/CCF fazem a instrução prefixada ver Q=0, mesmo que a instrução anterior tenha escrito F. O comportamento é importante para sequências de código deliberadamente construídas para identificar variantes de CPU. As diferenças entre Zilog NMOS, alguns Zilog CMOS, NEC e SGS/ST significam que um perfil de CPU deve ser selecionável caso a fidelidade a cada revisão seja necessária.

Fontes:
- [hoglet67/Z80Decoder — Undocumented Flags, SCF/CCF](https://github.com/hoglet67/Z80Decoder/wiki/Undocumented-Flags): padrão observado no Zilog NMOS e diferença entre Zilog/NEC/SGS/ST.
- [Z80Decoder — Unstable CCF/SCF Behaviour](https://github.com/hoglet67/Z80Decoder/wiki/Unstable-CCF-SCF-Behaviour): resultados medidos em Zilog NMOS/CMOS e NEC/SGS, incluindo dependência do Q.
- [Z80 from Schematics — known differences, Q and prefixes](https://github.com/rejunity/z80-from-schematics/blob/main/docs/known-differences.md): análise recente do Q, EX AF,AF' e da limpeza de Q por prefixos DD/FD/ED/CB.
- [ZOT — Q register model](https://github.com/antirez/ZOT/blob/main/z80-specs/z80_reference.md): fórmula de Q e comportamento esperado para SCF/CCF.

A implementação Luau rastreia escritas explícitas em F (não mera alteração numérica): o valor escrito é guardado em Q; a ausência de escrita limpa Q. O executor calcula X/Y de SCF/CCF pela fórmula acima, limpa o contexto anterior para DD/FD, expõe getQ() para diagnóstico e inclui q no snapshot de Machine. Os testes escritos cobrem CP com F numericamente inalterado, NOP, POP AF, EX AF,AF', SCF/CCF e DD/FD SCF/CCF. Eles ainda não foram executados em Luau/Roblox Studio; a suite z80ccf/z80ccfscr e comparação de hardware continuam necessárias.

## Cabeçalho de cartucho TMR SEGA

O cabeçalho padrão SMS/Game Gear ocupa 16 bytes e pode aparecer nos offsets `$1FF0`, `$3FF0` ou `$7FF0`. O BIOS procura a assinatura `TMR SEGA` nessas posições. O formato comum é:

| Offset relativo | Campo |
|---|---|
| `+0..+7` | Assinatura ASCII `TMR SEGA` |
| `+8..+9` | Reservado |
| `+10..+11` | Checksum de 16 bits (armazenado little-endian no cabeçalho comum) |
| `+12..+14` | Código de produto empacotado (2,5 bytes) |
| `+14` nibble baixo | Revisão do software |
| `+15` nibble alto | Região e sistema |
| `+15` nibble baixo | Tamanho declarado / seletor da faixa de checksum |

Códigos de região: `$3` SMS Japão, `$4` SMS Export, `$5` Game Gear Japão, `$6` Game Gear Export, `$7` Game Gear Internacional. Códigos de tamanho: `$A` 8 KiB, `$B` 16 KiB, `$C` 32 KiB, `$D` 48 KiB, `$E` 64 KiB, `$F` 128 KiB, `$0` 256 KiB, `$1` 512 KiB e `$2` 1 MiB. Alguns códigos são raros ou têm problemas em certas versões de BIOS.

**Atenção:** o valor de tamanho não é necessariamente o tamanho total do dump. Alguns títulos usam um valor menor para limitar o intervalo que o BIOS percorre durante a verificação de checksum. Cabeçalhos podem estar incorretos ou ausentes, principalmente em títulos japoneses; a presença da assinatura é uma indicação de metadata, não prova completa de autenticidade ou compatibilidade. O parser mantém o comprimento real da ROM separado e nunca trunca os bytes pelo valor declarado. O código de produto é um word BCD armazenado low-byte-first, mais o nibble alto do byte de versão como prefixo decimal: por exemplo, bytes `26 70 21` produzem `27026`; BCD inválido fica sem decodificação, mas os bytes crus permanecem disponíveis.

A decodificação BCD segue o layout descrito pelo SMS Power: as duas primeiras bytes codificam os quatro últimos dígitos em BCD little-endian; o nibble alto de `$7FFE` adiciona o prefixo que pode estender o número a cinco ou seis dígitos. Um nibble alto `$A` representa o prefixo decimal `10`, não o caractere hexadecimal `A`.

Fontes:
- [SMS Power — ROM Header](https://www.smspower.org/Development/ROMHeader): assinatura, offsets, campos, códigos de região e tabela de tamanho; nota sobre cabeçalhos incorretos e valores menores que o dump.
- [SMS Power — BIOSes](https://www.smspower.org/Development/BIOSes): busca do BIOS em três endereços, rejeição de região e checksum.
- [SMS Power — SDSC ROM Tag Specification](https://www.smspower.org/Development/SDSCROMTagSpecification): interpretação da região, checksum e faixas verificadas pelo BIOS.
- [WLA-DX — .SMSHEADER](https://wla-dx.readthedocs.io/en/latest/asmdiv.html#smsheader): campos de região, versão, tamanho e cálculo de checksum em ferramentas de desenvolvimento.

### Parser Luau

`CartridgeHeader.inspect(romBytes)` pesquisa `$7FF0`, `$3FF0` e `$1FF0`, em ordem, exige os 16 bytes completos e devolve metadata sem mutar o vetor de bytes. Retorna região/sistema, tamanho declarado, comprimento real, checksum armazenado, código de produto BCD quando válido, bytes crus de produto e versão. Região/tamanho desconhecidos e diferenças entre tamanho declarado e real viram avisos; ausência de cabeçalho também não impede a criação de `Machine`.

`Machine.new()` conserva os bytes originais no `SegaMapper`, guarda o metadata em `machine.cartridge` e executa `CartridgeHeader.verifyChecksum(romBytes, metadata, "sega")`; `Machine:getSnapshot()` inclui cópias defensivas de `cartridge` e `cartridgeChecksum`. A verificação só é aplicada ao cabeçalho no offset `$7FF0`, região SMS Export `$4`, mapper padrão Sega e códigos de faixa suportados. Soma bytes em acumulador de 16 bits, excluindo a área do cabeçalho, em `$0000-$7FEF` para código `$C`; adiciona `$8000-$1FFFF` para `$E/$F`; e adiciona `$20000-$3FFFF` para `$0`. O estado fica `verified`, `mismatch`, `incomplete` ou `not_checked`. Japão, Game Gear, cabeçalho em `$1FF0/$3FF0`, mapper não confirmado e tamanhos sem faixa segura não são declarados inválidos: ficam `not_checked`. Código `$D` e `$2` tem avisos por erros conhecidos em implementações BIOS. Nenhum resultado bloqueia a criação da máquina nem altera/trunca o ROM.

`CartridgeHeaderTests.lua` cobre assinatura, três offsets, prioridade `$7FF0`, região SMS/GG, códigos de tamanho, produto BCD válido/inválido, checksum armazenado, mismatch, verificação dos tamanhos `$C/$F/$0`, mapper/região sem suporte, faixa incompleta, campos desconhecidos, dump maior que o tamanho declarado, ROM sem header e header truncado. `MachineTests.lua` verifica o checksum pelo snapshot e a independência das cópias defensivas. Os testes foram escritos; esta sessão ainda não executou as suítes em runtime Roblox.

### Verificação do checksum pelo BIOS SMS Export

A rotina de checksum da BIOS Master System Export soma bytes em um acumulador de 16 bits e compara com o word little-endian em $7FFA-$7FFB. O intervalo depende do nibble inferior do byte $7FFF; o código $C verifica os primeiros 32 KiB antes do cabeçalho, $E/$F acrescentam a faixa bancável $8000-$1FFFF, e $0 acrescenta $20000-$3FFFF. A região alta precisa ser apresentada pelo mapper padrão Sega; o BIOS exportador verifica região $4. Não se deve aplicar a mesma rotina a cartuchos Codemasters, cujo cabeçalho/checksum é separado e usa outra estratégia. O BIOS japonês SMS e o Game Gear não impõem o mesmo teste de checksum exportador.

Fontes consultadas:
- [SMS Power — BIOSes, checksum disassembly](https://www.smspower.org/Development/BIOSes): rotina de soma de bytes, teste de região e janelas verificadas no mapper Sega.
- [SMS Power — ROM Header](https://www.smspower.org/Development/ROMHeader): checksum little-endian em $7FFA, tamanho usado para determinar a faixa e códigos $C/$E/$F/$0.
- [Maxim Zhao — Sega 8-bit Header Reader](https://github.com/maxim-zhao/sega8bitheaderreader): exemplos de checksum em little-endian e exclusão dos 16 bytes do cabeçalho.
- [SMS Power — Codemasters Header](https://www.smspower.org/Development/CodemastersHeader): formato alternativo e checksum próprio para cartuchos Codemasters.

A implementação cobre somente as faixas $C/$E/$F/$0 e retorna not_checked para os demais códigos, regiões e offsets. Códigos $D e $2 são sinalizados como problemáticos em BIOSes conhecidas. Para o tamanho $E (64 KiB), a faixa documentada alcança $1FFFF; se o dump não contém esses bytes, o resultado é incomplete, nunca um falso mismatch. O BIOS pode aceitar um tamanho declarado menor que o dump real; portanto, o parser mantém ambos os valores e não trunca a ROM. Mesmo nos casos verified, isto confirma apenas o checksum dessa rotina/faixa, não a autenticidade, mapper real ou compatibilidade total do jogo.


## Contador horizontal SMS e pino TH

O mapa de I/O compartilha os endereços $7E e $7F por direção: leituras retornam V-counter e H-counter, respectivamente; gravações em ambos chegam ao SN76489. O barramento permite que um dispositivo registre o callback de leitura e outro o de escrita no mesmo endereço, mas continua rejeitando dois proprietários para a mesma direção.

O H-counter apresentado no modo H32 tem 171 contagens por linha de 342 dots. A representação de oito bits segue E9–FF, salta para 00 e continua até 93; a documentação consultada descreve duas posições de dot por contagem e três contagens para quatro clocks do Z80. O valor é capturado quando o nível de saída de TH de qualquer porta de controle muda; a leitura em $7F conserva esse valor até uma nova transição. A implementação calcula a posição a partir do progresso T-state atual da linha e normaliza a contagem para as 171 posições no tamanho de linha NTSC/PAL atualmente modelado.

A ligação Machine -> ControllerPorts -> VDP captura o valor em alterações visíveis de TH geradas pela escrita em $3F. A fase de captura ainda tem granularidade de instrução porque o executor Z80 não expõe callbacks de cada M-cycle; o estado de latch de power-on também não foi medido em hardware e retorna zero determinístico até a primeira transição TH.

Referências consultadas:

- [SMS Power — GG Official Docs, seção H counter/V counter](https://www.smspower.org/Development/GGOfficialDocs?num=9): leitura em $7F, PSG na direção de escrita, 171 contagens/342 dots e saltos dos valores.
- [EmulationResources — Sega Master System VDP documentation](https://github.com/franckverrot/EmulationResources/blob/master/consoles/sms-gg/Sega%20Master%20System%20VDP%20documentation.txt): descrição de latch do H-counter em transições TH e retenção até a próxima transição; referência secundária que menciona testes num SMS 2.
- [MAME — Sega 315-5124 VDP](https://github.com/mamedev/mame/blob/master/src/devices/video/315_5124.cpp): segmentos horizontais de linha SMS usados como conferência independente do sequenciamento E9–93.

A cobertura determinística verifica as fronteiras E9/FF/00/93, retenção/substituição do latch, transições TH dos dois controles e a composição de leitura do VDP com escrita do PSG em $7E/$7F. Ela não substitui uma medição com console real nem teste de timing M-cycle no Roblox Studio.
