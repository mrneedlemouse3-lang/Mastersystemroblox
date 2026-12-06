# Gearsystem for Roblox — arquitetura inicial

## Objetivo
Construir uma implementação Luau de um emulador Sega Master System para Roblox, separada da experiência social. O alvo é fidelidade de hardware; uma demonstração gráfica ou uma ROM sintética não será considerada prova de compatibilidade.

## Camadas

- Gearsystem Core (src/ReplicatedStorage/Gearsystem/Core): CPU Z80, barramento/memória, cartucho e mappers, VDP, PSG, FM/YM2413, interrupções e temporização.
- Gearsystem World (src/ServerScriptService/Gearsystem/World): sessões por casa, seleção de jogos, slots P1/P2, transferência de liderança e espectadores.
- Gearsystem Interface (src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface): biblioteca, menus, controles móveis, TV interna e telão externo.

## Modelo de execução

1. Cada cliente executa localmente a instância determinística do emulador para a sessão que está jogando/assistindo.
2. O servidor é autoritativo para propriedade da sessão, ROM selecionada, ocupação de P1/P2 e validação/ordenação dos comandos de entrada.
3. A rede transporta mudanças de entrada e eventos de sessão em lotes; não transmite frames de vídeo nem envia um RemoteEvent por frame.
4. TV interna e telão externo apresentam a mesma saída visual da sessão da casa.
5. A saída de P1 promove P2 sem reiniciar a máquina nem apagar o estado; a saída de P2 libera apenas o segundo slot.

## Gearsystem Core: mapa inicial de memória

- $0000-$BFFF: janela do cartucho.
- $0000-$03FF: primeiros 1 KiB do banco ROM 0, fixos.
- $0400-$3FFF, $4000-$7FFF, $8000-$BFFF: três janelas ROM selecionáveis pelo mapper Sega padrão.
- $C000-$DFFF: 8 KiB de RAM do sistema.
- $E000-$FFFF: espelho da RAM do sistema.
- $FFFC-$FFFF: registradores de controle do mapper; escritas também ficam armazenadas na RAM espelhada e leituras retornam o valor da RAM.

O contrato atual é dividido em módulos sem dependência de serviços Roblox:

- Memory.lua implementa a RAM de trabalho e seu espelhamento.
- SegaMapper.lua implementa seleção de bancos ROM de 16 KiB.
- Bus.lua encaminha leituras para cartucho ou RAM e encaminha escritas do cartucho; na faixa de RAM, também grava no espelho de memória.
- IOPortBus.lua implementa o espaço independente de I/O Z80 de 16 bits, com dispatch pelos oito bits inferiores, handlers de dispositivos e valor open-bus configurável.
- Z80Registers.lua mantém os pares primários e alternativos, indexadores, contador R e flip-flops/modo de interrupção.
- Z80ALU.lua implementa operações aritméticas e lógicas puras de 8 bits e devolve as flags ao processador.
- Z80CPU.lua conecta os módulos anteriores em um executor incremental; aceita um I/O bus opcional para instruções de entrada/saída.

## VDP: interface CPU implementada

`VDP.lua` fornece a primeira camada de hardware gráfico e um renderizador inicial do fundo Mode 4 para a resolução padrão de 256×192. Mantém 16 KiB de VRAM dedicada, 32 bytes de CRAM, onze registradores e o endereço/código de acesso do VDP. A CPU acessa o dispositivo pelo `IOPortBus` nas portas $BE (dados) e $BF (controle/status).

O comando de controle é composto por dois bytes. O modo 00 prepara uma leitura de VRAM com prefetch e incremento do endereço; o modo 01 seleciona escrita de VRAM; o modo 10 escreve um dos registradores R0-R10 e também forma o endereço interno; o modo 11 seleciona escrita de CRAM. O acesso de dados limpa a sequência pendente de controle. Leituras da porta de dados usam o read-ahead buffer; escritas de dados atualizam VRAM e o buffer, exceto quando o modo CRAM está selecionado.

O renderizador decodifica tiles 8×8 em quatro planos de bits, busca atributos little-endian na name table (tile index, H/V flip, seleção de paleta e prioridade) e produz índices de paleta e prioridade por pixel. R2 seleciona a base da name table; R8/R9 fornecem scroll; R0 controla máscara da coluna esquerda e locks de scroll. `beginFrame()` captura R9, e `renderBackgroundFrame()` o chama automaticamente. A saída é uma matriz de 192×256 índices de CRAM, sem dependência de Roblox ou de Color3; `getPaletteRGB` expande uma entrada de CRAM para três canais de 8 bits.

O status expõe frame/VBlank pending, sprite overflow e sprite collision; leitura limpa os flags. A linha de interrupção de frame é afirmada quando o pending flag está setado e R1.IE0 está habilitado. `syncCPUInterrupt(cpu)` transmite esse estado para a entrada INT sensível a nível do Z80 (barramento de dados padrão $FF/RST $38 em IM 0). O chamador deve sincronizar após mudanças do VDP antes da próxima oportunidade de atendimento da CPU. A geração automática de VBlank/scanline, o contador de linha, IRQ por linha, acesso com wait states, sprites e composição de camadas ainda estão pendentes. Os modos de 224/240 linhas também não estão implementados.

## Mapa inicial de portas I/O do Master System

O I/O bus permite mapear dispositivos por endereço de 8 bits, mantendo o endereço Z80 completo disponível ao handler. A tabela abaixo é a referência inicial para os drivers; ainda não representa dispositivos implementados.

| Porta | Direção | Função documentada |
|---|---|---|
| $3E | saída | Memory Enables / controle de memória |
| $3F | saída | Controle das portas de joystick |
| $7E | entrada | Gun Spot vertical |
| $7F | entrada/saída | Gun Spot horizontal / escrita no PSG |
| $BE | entrada/saída | Dados do VDP |
| $BF | entrada/saída | Controle/status do VDP |
| $DC | entrada | Controle 1 |
| $DD | entrada | Controle 2 |

Fonte de referência: [SMS Power! — SMS Official Docs, seção Input/Output (I/O) Ports](https://www.smspower.org/Development/SMSOfficialDocs). A tabela considera a descrição geral Master System/Mark III; particularidades de revisão regional, light gun e periféricos devem ser validadas antes de implementar handlers.

## CPU Z80: estado do trabalho

A CPU foi iniciada com uma arquitetura em três unidades:

1. Register file: pares AF/BC/DE/HL e pares alternativos, IX/IY, SP/PC/WZ, I/R, IFF1/IFF2 e modo IM 0/1/2.
2. ULA: ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC e DEC, com S, Z, Y, H, X, P/V, N e C.
3. Executor: busca opcodes, atualiza PC/R, lê operandos, utiliza a ULA e o barramento, realiza operações de pilha e retorna o total agregado de T-states.

O subconjunto atual inclui NOP, HALT, LDs básicos, operações de 8 bits, INC/DEC, ADD HL,rr, saltos relativos/absolutos e condicionais, DJNZ, CALL/RET, RST, PUSH/POP, EX, DI/EI, CPL, SCF, CCF, DAA e as rotações RLCA/RRCA/RLA/RRA. Também existem IN A,(n), OUT (n),A, IN r,(C), IN (C), OUT (C),r, OUT (C),0 e IM 0/1/2.

### Limites do executor

Não é uma CPU Z80 completa nem uma emulação ciclo-a-ciclo. Estão pendentes a maior parte dos prefixos CB/ED/DD/FD, 16-bit ADC/SBC, rotações/deslocamentos prefixados, instruções de bloco, dispositivos reais no espaço de I/O, wait states, callbacks M-cycle, comportamento Q e validação completa de flags/timing. O I/O bus e o subconjunto de instruções estão disponíveis, mas ainda não foram ligados ao VDP, PSG ou portas de controle. Os opcodes ainda não implementados falham explicitamente. O executor aceita pedidos explícitos de INT/NMI, implementa IM 0/1/2, prioridade NMI, retorno de HALT e atraso de EI; ainda falta ligar os sinais reais do VDP e validar o comportamento ciclo-a-ciclo.

## Referência externa

A estrutura do estado do processador, as máscaras de flags e as tabelas de ciclos são estudadas a partir do repositório Gearsystem upstream. O snapshot, links para os arquivos e observações sobre GPL-3.0 estão registrados em docs/GEARSYSTEM_REFERENCE.md. As unidades Luau deste repositório foram escritas como módulos independentes; qualquer adaptação futura de código upstream exige revisão de licença e preservação de avisos.

## Limitações explícitas

Esta é uma primeira camada de acesso à memória e um executor parcial da CPU, não um subsistema de emulação completo. A RAM de cartucho, os demais efeitos dos bits de $FFFC, mappers alternativos, drivers concretos para PSG/controles, BIOS, renderizador e temporização do VDP, áudio e regras específicas de placas ainda não estão implementados. O VDP já possui memória, registradores, acesso por portas e renderização de fundo Mode 4 de 256×192, mas não renderiza sprites nem gera temporização/interrupções automaticamente. A CPU oferece uma API de pedido de INT/NMI, mas o VDP ainda não gera interrupções; a integração dos dispositivos e dos sinais de vídeo permanece pendente. O banco selecionado do mapper atual é reduzido ao número de bancos disponíveis; isso precisa de validação adicional para tamanhos incomuns e hardware de decodificação parcial.

## Regras de engenharia

- Core não depende de serviços Roblox quando isso puder ser evitado; relógio, áudio e vídeo devem ser abstraídos.
- World não implementa instruções Z80 nem renderização.
- Interface não decide autoridade de jogador ou propriedade de sessão.
- Comportamento determinístico deve ser coberto por testes antes de alegar compatibilidade com jogos reais.
- EditableImage, áudio e limites de memória/desempenho devem ser validados cedo no Roblox Studio, inclusive em dispositivos móveis.

## Estado deste commit

O núcleo possui RAM de trabalho, barramento de memória inicial, paginação ROM pelo mapper Sega padrão, register file Z80, ULA de 8 bits e um executor parcial para instruções base. Há testes sintéticos/exaustivos escritos para essas unidades, mas ainda precisam ser executados em Luau CLI ou Roblox Studio. Não há compatibilidade comprovada com ROMs reais, VDP fiel a ciclos, áudio integrado ou experiência jogável. Não distribuir ROMs comerciais; somente conteúdo próprio, de domínio público ou devidamente licenciado.

## Licenciamento

Antes de incorporar ou adaptar código do projeto Gearsystem upstream, revisar e cumprir a GPL-3.0 e preservar avisos de copyright. Não copiar código de terceiros sem registrar origem e licença. Definir explicitamente a licença final deste repositório antes de distribuir builds.