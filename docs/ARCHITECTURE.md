# Gearsystem for Roblox — arquitetura inicial

## Objetivo
Construir uma implementação Luau de um emulador Sega Master System para Roblox, separada da experiência social. O alvo é fidelidade de hardware; uma demonstração gráfica ou uma ROM sintética não será considerada prova de compatibilidade.

## Camadas

- Gearsystem Core (src/ReplicatedStorage/Gearsystem/Core): CPU Z80, barramento/memória, parser TMR SEGA e verificação limitada de checksum BIOS SMS Export, mappers, VDP, PSG, FM/YM2413, interrupções e temporização.
- Gearsystem World (src/ServerScriptService/Gearsystem/World): sessões por casa, seleção de jogos, slots P1/P2, transferência de liderança e espectadores.
- Gearsystem Interface (src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface): biblioteca, menus, controles móveis, TV interna e telão externo.

## Orquestração da máquina

`Machine.lua` é o ponto de composição de uma instância de console: constrói RAM, SegaMapper, MemoryControl ($3E), memory bus, I/O port bus, VDP, PSG SN76489, portas dos controles e Z80CPU. O método `step()` executa uma instrução/acknowledge inteiro e avança VDP e PSG pelo mesmo T-state total; `runFor()` repete esse ciclo. As portas $3E (e espelhos), $BE/$BF/$7E/$7F, $3F e os espelhos $DC/$DD são conectados durante a construção. Leituras de $7E/$7F vêm do VDP (V/H-counter), enquanto gravações nos mesmos endereços chegam ao PSG SN76489; o barramento permite a composição por direção. Transições reais de saída TH em $3F capturam o H-counter em $7F. A linha INT é sincronizada ao final do avanço VDP, para que o CPU a amostre na próxima fronteira de instrução.

A máquina recebe ROM como vetor de bytes e aceita perfil de região (NTSC/PAL) e revisão VDP (SMS1/SMS2). A saída `getVideoFrame()` é uma matriz de índices de paleta; a camada Roblox ainda deverá converter essa matriz para uma superfície visual. O PSG oferece `getMonoSample()` e, com `sampleRate` opcional, um buffer PCM mono retirado por `drainAudioSamples()`. Os controles são alimentados por `setControllerButton(player, button, pressed)` e lidos pela CPU em $DC/$DD. Este coordenador não faz I/O de arquivos, carregamento de assets nem transmissão de frames por rede.

## Modelo de execução

1. Cada cliente executa localmente a instância determinística do emulador para a sessão que está jogando/assistindo.
2. O servidor é autoritativo para propriedade da sessão, ROM selecionada, ocupação de P1/P2 e validação/ordenação dos comandos de entrada.
3. A rede transporta mudanças de entrada e eventos de sessão em lotes; não transmite frames de vídeo nem envia um RemoteEvent por frame.
4. TV interna e telão externo apresentam a mesma saída visual da sessão da casa.
5. A saída de P1 promove P2 sem reiniciar a máquina nem apagar o estado; a saída de P2 libera apenas o segundo slot.
6. Um espectador tardio pode pedir GetReplaySnapshot quando é membro da sessão; se o histórico ainda contém a sequência inicial, SessionInputTimelineReplayer reconstrói uma Machine nova desde o reset, reproduzindo checkpoints em fronteiras de instrução. Isso não é savestate e não coloca o replay automaticamente no ciclo de vida da casa.

## Gearsystem Core: mapa inicial de memória

- $0000-$BFFF: janela do cartucho.
- $0000-$03FF: primeiros 1 KiB do banco ROM 0, fixos.
- $0400-$3FFF, $4000-$7FFF, $8000-$BFFF: três janelas ROM selecionáveis pelo mapper Sega padrão.
- $C000-$DFFF: 8 KiB de RAM do sistema.
- $E000-$FFFF: espelho da RAM do sistema.
- $FFFC-$FFFF: registradores de controle do mapper; escritas também ficam armazenadas na RAM espelhada e leituras retornam o valor da RAM.

O contrato atual é dividido em módulos sem dependência de serviços Roblox:

- Memory.lua implementa a RAM de trabalho e seu espelhamento.
- SegaMapper.lua implementa seleção de bancos ROM de 16 KiB e SRAM opcional de cartucho em janelas do slot 2 e C000-FFFF.
- Bus.lua encaminha leituras/escritas para ROM, SRAM de cartucho sobreposta ou RAM interna. SRAM ativa tem precedência no endereço mapeado e impede a escrita dupla na RAM interna. Consulta MemoryControl para aplicar o gating de cartucho (bit 6) e RAM interna (bit 4).
- MemoryControl.lua implementa os enables ativos-baixos de $3E, espelhados nas portas pares $00-$3E; o bit 2 controla o acesso ao chip de controles.
- IOPortBus.lua implementa o espaço independente de I/O Z80 de 16 bits, com dispatch pelos oito bits inferiores, handlers por direção e composição de leitura/escrita de dispositivos distintos no mesmo endereço; conflitos na mesma direção continuam sendo rejeitados.
- Z80Registers.lua mantém os pares primários e alternativos, indexadores, contador R e flip-flops/modo de interrupção.
- Z80ALU.lua implementa operações aritméticas e lógicas puras de 8 bits e devolve as flags ao processador.
- Z80CPU.lua conecta os módulos anteriores em um executor incremental; aceita um I/O bus opcional para instruções de entrada/saída.


## Registrador Memory Enables ($3E)

`MemoryControl.lua` modela os bits ativos-baixos do registrador de habilitação da placa. O perfil padrão da máquina é `$AB`: bit 6 baixo mantém o cartucho ativo; bit 4 baixo mantém a RAM interna ativa; bit 2 baixo mantém a interface de controles ativa; bits 3, 5 e 7 altos deixam BIOS, card e expansão desabilitados. Esse perfil é intencional porque a máquina recebe uma ROM de cartucho diretamente e não executa BIOS; equivale ao estado comum depois que o BIOS seleciona o cartucho, não ao power-on real.

Os writes do registrador são decodificados nos endereços pares de I/O `$00-$3E`, com `$3E` como endereço convencional. O bit 6 bloqueia leituras/escritas no mapper/cartucho; o bit 4 bloqueia acesso à RAM de sistema em `$C000-$FFFF`; o bit 2 faz as portas de controle `$DC/$DD` retornarem linhas inativas e ignora os writes em `$3F`. VDP e PSG continuam disponíveis em seus endereços próprios, pois são dispositivos independentes. Writes em `$FFFC-$FFFF` ainda chegam ao espelho de RAM quando a RAM está habilitada; com o cartucho desabilitado, não chegam aos registradores do mapper.

BIOS, card slot e expansão não possuem dispositivos montados nesta versão. SRAM opcional do mapper Sega é implementada nos overlays de `$FFFC` (veja a seção seguinte), mas detecção automática da capacidade e persistência entre sessões ainda estão pendentes. O valor `$AB` pode ser substituído por `Machine.new(romBytes, {memoryControlValue = ...})` e `reset()` restaura o perfil selecionado.

## SRAM opcional do cartucho Sega

`SegaMapper.new(romBytes, {cartridgeRAMSize = 0, cartridgeRAMFillValue = 0})` aceita tamanhos 0, 8 KiB, 16 KiB ou 32 KiB; zero mantém o comportamento ROM-only. `$FFFC` bit 3 mapeia SRAM em `$8000-$BFFF`; bit 2 seleciona a metade de 16 KiB (apenas para 32 KiB) nessa janela; bit 4 mapeia a primeira janela de SRAM em `$C000-$FFFF`. Com 8 KiB, os dados são repetidos para preencher a janela de 16 KiB. O bit 2 não troca a metade usada no overlay C000; esse caminho usa o primeiro segmento de 16 KiB.

Quando o bit 4 do mapper expõe SRAM em `$C000-$FFFF`, a RAM interna deve ser desabilitada pelo bit 4 do registrador de I/O `$3E` para evitar contenção de barramento. O valor usual do MemoryControl para este caso é `$BB` (cartucho e controles ligados, RAM interna desligada). O Bus consulta primeiro o mapper e usa a SRAM quando ativa; se a SRAM não responde, encaminha para a RAM interna apenas quando ela estiver habilitada.

A SRAM sobrevive ao `SegaMapper:reset()` e ao `Machine:reset()` da instância, mas ainda não é persistida entre sessões Roblox. O projeto não detecta automaticamente o tamanho da SRAM pela ROM/header; o carregador futuro deve identificar a capacidade licenciada/descrita pelo cartucho e fornecer as opções ao construtor.

Bits `$FFFC` 7 (ROM-write enable) e 1–0 (bank shift de revisões específicas) permanecem pendentes. Mappers Codemasters e outros não-Sega também não estão implementados.
## VDP: interface CPU, renderização e sprites Mode 4

`VDP.lua` fornece a interface CPU/VDP pelas portas $BE (dados) e $BF (controle/status), com 16 KiB VRAM, 32 bytes CRAM e registradores R0-R10. A escrita de controle em dois bytes seleciona leitura/escrita de VRAM, escrita de registrador ou escrita de CRAM. O caminho de dados implementa prefetch/read-ahead, incremento de endereço e escrita de VRAM/CRAM.

O fundo Mode 4 padrão de 256×192 decodifica tiles 8×8 de quatro planos de bits. A name table little-endian fornece índice de tile, H/V flip, palette select e priority. R2 seleciona a base da name table; R8 controla scroll horizontal (incluindo fine scroll e blanking da borda esquerda), R9 controla scroll vertical; R7 seleciona a cor border/backdrop na segunda metade da CRAM; R0 controla left-column blank e os locks de scroll. `beginFrame()` captura o V-scroll em R9; `renderBackgroundFrame()` chama esse método e retorna 192×256 índices de paleta com máscara de prioridade por pixel. `getPaletteRGB` converte um dos 32 valores de CRAM para canais RGB de oito bits.

Sprites Mode 4:
- SAT base é selecionada por R5; tabela Y de 64 entradas, terminador $D0 e pares X/padrão em SAT+$80.
- Até oito sprites intersectando uma linha são renderizados; o nono ativa overflow. `renderSpriteLine` devolve os pixels e metadata da avaliação, e o primeiro índice recusado fica no snapshot.
- R1 seleciona sprites de 8×8 ou 8×16 e magnificação 1×/2×; R0 bit3 desloca sprites oito pixels para a esquerda e bit5 mascara a primeira coluna; R6 seleciona a metade VRAM dos padrões. O VDP aceita perfil `sms1` (somente os quatro primeiros sprites por linha são ampliados horizontalmente) ou `sms2` (todos os oito), com SMS2 como padrão.
- Sprites usam a segunda paleta e cor zero transparente. Entradas anteriores da SAT têm prioridade visual. Sobreposição de pixels opacos ativa collision. A avaliação/overflow ocorre mesmo com o display desabilitado, mas a geração de colisão e a emissão de pixels não.
- `renderFrame()` compõe os sprites sobre o fundo, respeitando a prioridade dos tiles de fundo e deixando cor zero transparente.

O status VDP expõe frame pending, line pending, sprite overflow e sprite collision; bit 7 do status diferencia VINT (1) e HINT (0). A linha INT combina frame pending com R1.IE0 e line pending com R0.IE1. `syncCPUInterrupt(cpu)` atualiza a linha INT sensível a nível do Z80. A leitura de status $BF limpa ambos os pedidos e os flags de sprite.

### Relógio de scanline e interrupções

O VDP aceita `advanceTStates(tStateCount, cpu?)`. O perfil NTSC usa 228 T-states × 262 linhas; PAL usa 230 × 313. A porta $7E devolve o V-counter, com wrap SMS padrão para Mode 4 192-line: NTSC $00–$DA/$D5–$FF; PAL $00–$F2/$BA–$FF.

R10 é aplicado pelo contador raster: HINT fica pendente perto do HBlank (203 T-states arredondados), o contador é processado nas linhas 0–192 e sob underflow nas linhas ativas gera HINT; a primeira linha VBlank é contada, mas o underflow nela é suprimido. Assim, R10 $C0–$FF não gera HINT no modo padrão. VINT fica pendente aproximadamente 202 T-states depois do início da scanline 192. Os eventos são arredondados ao T-state inteiro a partir de medições em master clocks. O H-counter modela 171 posições por scanline e a sequência $E9-$FF/$00-$93, com captura do valor nas transições de nível TH de P1/P2; a posição é escalada pelo progresso T-state da linha NTSC/PAL agregada.

A CPU é sincronizada no fim da chamada a `advanceTStates`, e ainda aceita interrupção em fronteiras de instrução completa. Como Machine avança o VDP após cada instrução, o instante da transição TH dentro de uma instrução OUT é aproximado e não é um latch M-cycle exato. O scheduler deve chamar o avanço do VDP após cada `Z80CPU:step()`, passando os T-states consumidos. Não existe ainda callback a cada M-cycle.

A saída gráfica do Core continua sendo uma matriz de índices de paleta. FrameSurface na Interface converte esses índices em pixels RGBA para EditableImage compartilhável entre TV e telão; permissões, orçamento e desempenho precisam ser validados no Roblox Studio. Ainda faltam modos 224/240, wait states durante display ativo e temporização sub-T-state/M-cycle.

## Mapa inicial de portas I/O do Master System

O I/O bus permite mapear dispositivos por endereço de 8 bits e direção, mantendo o endereço Z80 completo disponível ao handler. A tabela abaixo combina a referência dos dispositivos com o estado dos handlers existentes; o latch TH do H-counter está implementado, mas a aquisição do Light Phaser ainda não está.

| Porta | Direção | Função documentada |
|---|---|---|
| $3E | saída | Memory Enables / controle de memória |
| $3F | saída | Controle das portas de joystick |
| $7E | entrada | V-counter / posição vertical de light gun (o handler atual retorna V-counter) |
| $7F | entrada/saída | H-counter capturado por TH (leitura) / escrita no PSG; Gun Spot não implementado |
| $BE | entrada/saída | Dados do VDP |
| $BF | entrada/saída | Controle/status do VDP |
| $DC | entrada | Controle 1 |
| $DD | entrada | Controle 2 |

Fonte de referência: [SMS Power! — SMS Official Docs, seção Input/Output (I/O) Ports](https://www.smspower.org/Development/SMSOfficialDocs). A tabela considera a descrição geral Master System/Mark III. Os handlers atuais cobrem V/H-counter, PSG e joypads digitais com latch do H-counter em transições TH; leitura de posição pelo Light Phaser, Sports Pad e detalhes de revisão regional continuam pendentes.


## Áudio Master System — PSG SN76489

O driver `PSG.lua` recebe escritas nas portas $7E/$7F (espelhos de saída) e implementa o protocolo de latch/data do SN76489: bit 7 escolhe latch versus continuação; bits 6–5 selecionam o canal; bit 4 seleciona tom/ruído versus volume; os quatro bits baixos carregam o dado inicial. Para os canais de tom, o próximo byte preenche os seis bits altos e a seleção de registrador permanece ativa. Os registros de tom são atualizados imediatamente, sem aguardar o byte complementar; o contador ativo continua sua meia-onda e só recarrega com o valor novo quando chega a zero.

O relógio lógico divide a entrada por 16 antes de atualizar os contadores de tom. O divisor de tom tem dez bits; no modelo SMS, valores 0 e 1 mantêm a saída em nível alto, enquanto 2–1023 produzem frequência nominal clock/(32×divisor). A entrada é 3.579.545 Hz em NTSC e 3.546.893 Hz em PAL. O canal de ruído usa divisores internos $10/$20/$40 (com a transição LFSR a cada segunda expiração, nos flancos 0→1) ou transições crescentes do terceiro tom. O modo branco SMS usa um registrador de deslocamento de 16 bits, taps 0 e 3 (máscara $0009) e realimentação no bit 15; o modo periódico realimenta o bit 0. A tabela de volume implementa passos aproximados de 2 dB e mute no valor $F.

O método `advanceTStates()` é independente do Roblox. Opcionalmente, `Machine.new(..., {sampleRate = 44100})` captura PCM mono em buffer circular limitado e `drainAudioSamples()` retira as amostras. O modelo ainda não reproduz filtros, amplitude absoluta, nível DC nem mixagem analógica do console; a amostragem é arredondada para T-state e o scheduler ainda aplica escritas I/O dentro de uma instrução completa antes de avançar o PSG pelo total dessa instrução.

## Joypads digitais

`ControllerPorts.lua` modela entradas ativas-baixas: o hardware reporta 1 quando o botão está solto e 0 quando pressionado. P1 ocupa os seis bits inferiores de $DC; P2 usa os bits 6–7 de $DC e 0–3 de $DD. RESET/CONT permanecem altos no perfil simples sem esses periféricos. O registrador $3F conserva direção e nível de saída; TH input é tratado como pull-up e TH output lê o bit de nível correspondente. O handler é instalado em $DC/$DD e nos intervalos de espelho documentados, e $3F/$espelhos ímpares.

Os controles são definidos externamente por `Machine:setControllerButton(1, "Up", true)` (ou P2). A escrita em $3F detecta mudanças reais dos níveis de saída TH e aciona o latch do H-counter; isso não implementa aquisição de posição do Light Phaser nem entradas TR. A arquitetura social deve traduzir a propriedade P1/P2 de cada casa em mudanças de entrada para a máquina local; não deve retransmitir frames de áudio/vídeo pelo servidor. Light gun, Sports Pad e protocolos completos de periféricos ainda não estão implementados.
## CPU Z80: estado do trabalho

A CPU foi iniciada com uma arquitetura em três unidades:

1. Register file: pares AF/BC/DE/HL e pares alternativos, IX/IY, SP/PC/WZ, I/R, IFF1/IFF2 e modo IM 0/1/2; o executor mantém também o latch Q interno.
2. ULA: ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC e DEC, com S, Z, Y, H, X, P/V, N e C.
3. Executor: busca opcodes, atualiza PC/R, lê operandos, utiliza a ULA e o barramento, realiza operações de pilha e retorna o total agregado de T-states.

O subconjunto atual inclui NOP, HALT, LDs básicos, operações de 8 bits, INC/DEC, ADD HL,rr, saltos relativos/absolutos e condicionais, DJNZ, CALL/RET, RST, PUSH/POP, EX AF/EXX/EX DE,HL/EX (SP),HL, DI/EI, CPL, SCF, CCF, DAA e as rotações RLCA/RRCA/RLA/RRA. O grupo CB de 256 códigos está implementado para RLC/RRC/RL/RR/SLA/SRA/SLL/SRL, BIT/RES/SET em B,C,D,E,H,L,(HL),A, com ciclos agregados de 8 T para registradores, 12 T para BIT (HL) e 15 T para RMW (HL). Também existem IN A,(n), OUT (n),A, IN r,(C), IN (C), OUT (C),r, OUT (C),0 e as famílias ED I/O, aritmética 16-bit, loads de pares, NEG, RETN/RETI, I/R, RRD/RLD e operações de bloco, além de IM 0/1/2. Uma primeira fatia DD/FD implementa IX/IY, index high/low, acesso com deslocamento, operações de pilha, troca via (SP), JP/LD SP indiretos e DDCB/FDCB.

### Limites do executor

Não é uma CPU Z80 completa nem uma emulação ciclo-a-ciclo. O grupo CB de 256 códigos está implementado para os oito shifts/rotates, BIT, RES e SET em B,C,D,E,H,L,(HL),A. A parte ED inclui I/O por `(C)`, IM 0/1/2, ADC/SBC HL,rr, loads de pares por endereço absoluto, NEG, RETN/RETI, transferências I/R, RRD/RLD e famílias de transferência/comparação/I/O em bloco com repetição. Todos os 256 códigos secundários ED são decodificados para o perfil NMOS, incluindo aliases e NOPs reservados; os prefixos DD/FD ainda estão parcialmente implementados para a primeira fatia de IX/IY, com opcodes e casos de clone por validar. Faltam callbacks M-cycle, wait states e validação integral de flags, WZ/MEMPTR, Q e temporização. O latch Q básico de SCF/CCF implementa a fórmula NMOS Zilog para X/Y e é limpo por instruções sem escrita de F, POP AF, EX AF,AF' e prefixos DD/FD; ainda precisa passar por z80ccf/z80ccfscr e comparação entre clones. O latch WZ segue um conjunto de regras NMOS reconstruídas por engenharia reversa: BIT n,(HL) lê X/Y do latch anterior, enquanto BIT indexado usa o endereço efetivo; loads/stores, saltos, instruções ED e operações em bloco também atualizam o latch conforme a instrução. Isso ainda precisa passar pela suite z80memptr e por validação em variantes do Z80. Nas instruções de I/O em bloco, INI/IND usam o BC original no endereço de entrada; OUTI/OUTD leem (HL), decrementam B e usam o B decrementado no endereço de saída. O estado MEMPTR também é distinto entre entrada e saída, e LDI/LDD não atualizam WZ. Os códigos implementam essas regras no nível agregado, não o instante interno de cada T-state. O I/O bus está ligado ao VDP, PSG e portas de joypad digitais. O subsistema de controles modela botões ativos-baixos e espelhos de $DC/$DD, bem como direção/nível das linhas TH via $3F; periféricos Light Phaser/Sports Pad e sinais TR ainda não estão implementados. Os opcodes ainda não implementados falham explicitamente. O executor aceita pedidos explícitos de INT/NMI, implementa IM 0/1/2, prioridade NMI, retorno de HALT e atraso de EI.

## Referência externa

A estrutura do estado do processador, as máscaras de flags e as tabelas de ciclos são estudadas a partir do repositório Gearsystem upstream. O snapshot, links para os arquivos e observações sobre GPL-3.0 estão registrados em docs/GEARSYSTEM_REFERENCE.md. As unidades Luau deste repositório foram escritas como módulos independentes; qualquer adaptação futura de código upstream exige revisão de licença e preservação de avisos.

## Limitações explícitas

Esta é uma primeira camada de acesso à memória e um executor parcial da CPU, não um subsistema de emulação completo. A RAM de cartucho, os demais efeitos dos bits de $FFFC, mappers alternativos, BIOS real, slots card/expansão, renderizador Roblox, FM/YM2413 e regras específicas de placas ainda não estão implementados. O VDP tem memória, registradores, renderização Mode 4, V/H-counter e latch HCounter por TH, além de temporização NTSC/PAL agregada com VINT/HINT aproximados. O instante de captura de TH, os wait states e os callbacks por M-cycle ainda não são exatos. O PSG digital SN76489 e os joypads comuns estão conectados, mas a saída PCM ainda não foi ligada a um dispositivo de áudio Roblox e a fidelidade analógica não foi validada. O banco selecionado do mapper atual é reduzido ao número de bancos disponíveis; isso precisa de validação adicional para tamanhos incomuns e hardware de decodificação parcial.

## Regras de engenharia

- Core não depende de serviços Roblox quando isso puder ser evitado; relógio, áudio e vídeo devem ser abstraídos.
- World não implementa instruções Z80 nem renderização.
- Interface não decide autoridade de jogador ou propriedade de sessão.
- Comportamento determinístico deve ser coberto por testes antes de alegar compatibilidade com jogos reais.
- EditableImage, áudio e limites de memória/desempenho devem ser validados cedo no Roblox Studio, inclusive em dispositivos móveis.

## Estado deste commit

O núcleo possui RAM de trabalho, parser TMR SEGA não-invasivo e verificação restrita de checksum para SMS Export/mapper Sega, barramentos separados, mapper Sega com SRAM opcional, executor Z80 parcial com CB completo, mapa ED inteiro decodificado para perfil NMOS e uma primeira fatia DD/FD para IX/IY, VDP Mode 4 com relógio agregado NTSC/PAL, PSG SN76489 digital, joypads ativos-baixos e classe Machine integrada. Há testes determinísticos para CPU, VDP, PSG, controles, cartuchos, sessão/replay e integração; a CI compila os scripts com Luau 0.749 e executa as 23 suítes no Luau CLI. Isso não substitui testes na Engine/Roblox Studio. Ainda não há compatibilidade comprovada com ROMs comerciais/diferentes, VDP/CPU fiel a ciclos, áudio reproduzido na plataforma Roblox ou experiência social jogável de ponta a ponta. Não distribuir ROMs comerciais; somente conteúdo próprio, de domínio público ou devidamente licenciado.

## Licenciamento

Antes de incorporar ou adaptar código do projeto Gearsystem upstream, revisar e cumprir a GPL-3.0 e preservar avisos de copyright. Não copiar código de terceiros sem registrar origem e licença. Definir explicitamente a licença final deste repositório antes de distribuir builds.

## Encerramento do runtime de uma casa

`HouseSessionRuntime` coordena recursos criados para uma única sessão local. Seu método `stop()` interrompe o runner, desconecta os listeners do bridge e invalida respostas assíncronas pendentes, mas mantém os objetos reutilizáveis. Quando a sessão local deixa de existir, o chamador deve usar `destroy()`: ele executa primeiro `stop()`, depois destrói o `EmulationRunner` (que libera a superfície se for seu proprietário) e o `SessionInputClientBridge` (que destrói bindings, router e sender). A limpeza de cada componente é tentada mesmo se outra etapa falhar; o primeiro erro é devolvido ao chamador. Os componentes entregues ao runtime devem, portanto, ser instâncias dedicadas àquela casa e não compartilhadas com outra sessão.


## Inicialização transacional do serviço de sessões

`SessionService:start()` só marca o serviço como iniciado depois que todas as seis assinaturas de eventos forem conectadas. Se qualquer conexão falhar ou não devolver um objeto desconectável, as conexões já abertas são desconectadas e o callback de `GetReplaySnapshot` é removido somente se ainda pertencer a esta instância. A inicialização retorna `false, "remote_connection_failed"`; o chamador pode corrigir a configuração e tentar novamente sem deixar listeners parciais ativos.

## Registro server-side de casas

`HouseRegistry.lua` mantém o mapa em memória de registros de casas que o bootstrap confiável do servidor já validou. Cada registro exige `id`, `ownerUserId` e uma referência não nula a `model`; o módulo não procura modelos no Workspace nem aceita registro iniciado por cliente. IDs duplicados são rejeitados. `resolve(houseId)` fornece o registro para o callback `resolveHouse` do SessionService, e `isOwner(houseId, userId)` pode ser usado pelo callback `isHouseOwner`. A remoção aceita opcionalmente o objeto esperado e recusa limpar um registro diferente, protegendo contra callbacks de cleanup atrasados. O registry é apenas o índice de registros vivos: descoberta de modelos, autorização de proximidade, criação de remotes e associação de sessões ainda pertencem ao bootstrap de servidor, que não está implementado.


A validação de `HouseRegistry.ownerUserId` limita identificadores a inteiros positivos exatamente representáveis (`1..9007199254740991`). Isso evita aceitar números inteiros fora do intervalo seguro da representação numérica do Luau, que poderiam colidir por arredondamento ou não identificar o mesmo jogador de forma confiável.


## Unicidade de modelos no HouseRegistry

Cada referência física de modelo pode pertencer a no máximo um registro do HouseRegistry. IDs distintos apontando para a mesma Instance/tabela são rejeitados com "house_model_already_registered", evitando que uma mesma casa física seja resolvida como duas casas lógicas com proprietários ou sessões diferentes. A validação é feita no registro server-side antes da mutação do mapa.

## Descoberta de casas no servidor

`HouseDiscovery.lua` é um adapter de ciclo de vida, não um bootstrap de jogo. O servidor fornece um container confiável; filhos diretos que sejam `Model` e tenham os atributos `GearsystemHouseId` e `OwnerUserId` são candidatos ao `HouseRegistry`. Os sinais ChildAdded/ChildRemoved são conectados antes da enumeração inicial. A inicialização é transacional e a limpeza usa a identidade do registro para não remover substitutos. Atributos configurados por clientes não são uma fonte de autoridade: o bootstrap deve controlar a criação/configuração dos modelos e proteger o container. O adapter não cria remotes, não valida proximidade, não escolhe jogos e não instancia máquinas.
