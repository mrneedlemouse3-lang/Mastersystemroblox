# Testes e critérios de validação

A estrutura de testes deve evoluir em camadas:

1. CPU: opcodes, flags, registradores, prefixos, interrupções e ciclos T.
2. Memória/cartucho: espelhamento, bancos, mappers e limites de ROM.
3. VDP: modos, registradores, interrupções, sprites, scroll e timing.
4. Áudio: PSG, FM opcional, mixer e integração com a API Roblox.
5. Integração: ROMs de teste sintéticas e, quando legalmente permitido, jogos licenciados.
6. World: isolamento de casas, P1/P2, promoção de P2 e espectadores.

## Como executar todos os testes no Roblox Studio

Com o projeto sincronizado pelo Rojo e aberto no Roblox Studio, execute no Command Bar:

    local tests = require(game:GetService("ServerStorage")
        :WaitForChild("GearsystemTests")
        :WaitForChild("RunCoreTests"))
    assert(tests.run())
    print("Gearsystem Core, World and SessionService tests passed")

O executor chama CartridgeHeaderTests, MemoryTests, SegaMapperTests, BusTests, IOPortBusTests, MemoryControlTests, ControllerPortsTests, PSGTests, VDPTests, MachineTests, Z80ALUTests, Z80RegistersTests, WorldSessionTests, WorldSessionServiceTests, FrameSurfaceTests, EmulationRunnerTests, SessionInputRouterTests, SessionInputSenderTests, SessionInputBindingsTests, StudioAudioStreamWriterAdapterTests e Z80CPUTests em sequência. Cada suíte também pode ser executada individualmente, requerendo o respectivo ModuleScript na pasta ServerStorage/GearsystemTests e chamando sua função run().

## Como executar no Luau CLI

Com o interpretador Luau construído a partir da mesma release fixada pela CI:

    python3 tests/run_luau_cli_tests.py .tools/luau-build/luau

O script copia src/ e tests/ para uma pasta temporária, traduz somente as expressões de importação de ModuleScripts Roblox para caminhos relativos aceitos pelo Luau CLI e executa as mesmas funções run() das 23 suítes determinísticas. A árvore original do projeto não é modificada. O harness não simula serviços ou APIs da Engine Roblox; ele valida a lógica determinística do Core fora do Studio.

## Cobertura atual

- SessionInputTimelineReplayer: reconstrói uma Machine resetada a partir de histórico completo desde sequence zero, valida tempo/revisões/identidades/snapshot final, avança em lotes limitados de instruções inteiras, preserva eventos P1/P2 e promoção, rejeita histórico truncado ou inconsistente e expõe o overshoot real do clock. Usa Machine sintética e não prova compatibilidade com ROM real nem sincronização ciclo-a-ciclo.
- SessionInputClientBridge: conecta SessionUpdate/RequestResult, pode requisitar GetReplaySnapshot por RemoteFunction, ignora outras casas, aplica snapshot ao router antes do sender, atualiza bindings apenas quando uma nova vaga/epoch ativa o jogador, encaminha resultados de input e outras operações, instala listeners antes das solicitações e limpa listeners em falhas/stop/destroy. Usa sinais simulados; não executa eventos reais da Engine.
- Sessões World: exclusividade de uma única sessão ativa de jogador entre casas, remoção global de espectadores/participantes no evento de desconexão e checkpoints P1/P2 com relógio injetável, ordem cronológica, retenção circular limitada e sinalização quando o histórico inicial foi descartado.
- FrameSurface: converte frames Mode 4 indexados em CRAM para buffer RGBA 256×192, compartilha uma EditableImage entre dois ImageLabels, reutiliza buffer, empacota RGBA em uma escrita u32 little-endian por pixel, valida dimensões/índices e restaura os conteúdos/libera a imagem. Os testes injetam API de buffer/AssetService e não executam EditableImage real.
- EmulationRunner: clock fixo NTSC/PAL, orçamento derivado do timing VDP, carry de T-states fracionários e dívida por overshoot de instrução, apresentação inicial e a cada frame concluído, descarte limitado de backlog e contagem de frames/ciclos perdidos, drenagem de PCM, start/stop/destroy, erros e rejeição de delta inválido. Usa doubles para Machine, RunService, superfície e áudio; não testa a carga de CPU nem a Engine real.
- SessionInputRouter: aplica snapshots de entrada P1/P2, valida houseId/sessionId/inputEpoch/sequence, rejeita duplicatas e eventos atrasados, preserva a sequência ao promover P2 para P1, limpa os dois pads no encerramento e ignora snapshots de sessões antigas. Usa uma Machine simulada e não testa RemoteEvents reais.
- SessionInputSender: constrói SubmitInput com houseId/inputEpoch/sequence/button/pressed sem enviar UserId, retoma do baseline p1/p2 do servidor, preserva sequência na promoção P2→P1, troca epoch, ignora snapshots atrasados, rejeita espectadores, trata falhas do RemoteEvent e erros de RequestResult. Usa RemoteEvent simulado.
- SessionInputBindings: liga ações por ContextActionService a teclado, setas, gamepad e touch buttons; acompanha múltiplos InputObjects simultâneos por KeyCode/TouchId, trata Begin/End/Cancel, guarda o estado físico enquanto o sender está inativo, permite refresh após ativação, não solta botões previamente mantidos por outra fonte de entrada e remove os bindings ao destruir; quando touch buttons estão ativos, exige o sentinel KeyCode.Unknown para distinguir TouchId. Usa doubles; não mede posicionamento/latência de botões touch reais na Engine.
- StudioAudioStreamWriterAdapter: converte lotes PCM mono em buffers Float32 e os envia ao AudioStreamWriter, respeita Space()/backpressure, mantém fila limitada com descarte do áudio mais antigo, contabiliza samples aceitos/escritos/descartados/clipados, valida NaN/rate/layout, e gerencia ownership do writer. Testa um writer/buffer simulado; não testa engine audio real nem uso em experiência publicada.
- SessionService: RemoteEvent sender é a fonte do UserId; owner/game catalog/access checks são server-side; GetReplaySnapshot exige papel e acesso da casa, limita consultas a duas por segundo por jogador por padrão, rejeita regressões do relógio e limpa o estado no PlayerRemoving/stop(); start/join/watch/input/leave são encaminhados ao SessionManager; resultados de request são privados; updates só são enviados a jogadores com papel ativo ou que passam no callback de acesso à casa. Os doubles testam o contrato do adaptador, mas não simulam a engine Roblox.
- Sessões World: autorização do proprietário e catálogo de jogos, isolamento por casa, P1/P2 condicionado à quantidade de jogadores definida pelo catálogo, espectadores, validação/ordenação de entradas, rejeição de sequências repetidas e valores numéricos acima do limite de inteiros exatos (2^53-1), liberação de P2, promoção de P2 com estado de botões preservado e encerramento quando P1 sai sem P2.
- Cabeçalho de cartucho: assinatura TMR SEGA nos offsets $1FF0/$3FF0/$7FF0, preferência pelo offset padrão, checksum little-endian armazenado e verificação BIOS SMS Export para faixas $C/$E/$F/$0: checksum válido, mismatch, regiões/mappers sem suporte, faixa incompleta e código não suportado; também cobre região/tamanho, produto BCD válido/inválido, códigos de tamanho problemáticos, bytes malformados, ROM sem header, header truncado e diferença entre tamanho declarado e dump real sem truncamento.
- RAM: mapa de 8 KiB em $C000-$DFFF, espelhamento em $E000-$FFFF, escritas, reset, truncamento e wrap de endereço.
- Mapper Sega: ROM sintética com bancos distintos, janela fixa de 1 KiB, seleção das três janelas ROM de 16 KiB, registradores, bytes ausentes no banco final e SRAM opcional 8/16/32 KiB. Verifica mapeamento no slot 2, seleção dos dois bancos de 16 KiB por $FFFC bits 3/2, overlay C000-FFFF por bit 4, espelhamento de 8 KiB, persistência em reset e capacidade inválida.
- Barramento: separação entre cartucho e RAM, espelhamento de RAM, escrita simultânea dos registradores do mapper na RAM, bloqueio de acesso por bit 6 (cartucho) e bit 4 (RAM) de $3E, e roteamento de leitura/escrita para SRAM mapeada no slot 2 ou na janela C000-FFFF, sem escrita dupla na RAM interna.
- MemoryControl: perfil inicial $AB, decodificação ativa-baixa de cartucho/RAM/controles/BIOS/card/expansão, mirrors de escrita nos endereços pares $00-$3E e reset.
- Barramento de I/O: mapeamento individual de portas, endereços de 16 bits, callbacks de leitura/escrita, open-bus configurável, duplicação e remoção de mapeamentos.
- Máquina integrada: composição CPU/RAM/mapper/barramentos/VDP/PSG/controles e metadata TMR SEGA e resultado limitado de checksum preservados no snapshot com cópias defensivas, sem truncar ROM por tamanho declarado, escrita de VRAM e PSG por código Z80, clocks CPU/VDP/PSG sincronizados por T-states agregados, reset de componentes, configuração PAL/SMS1, encaminhamento de VINT para INT Z80, leitura de joypad, captura PCM mono opcional e configuração/persistência de SRAM após reset.
- PSG SN76489: protocolo latch/data, latch persistente, atualizações imediatas de divisor, 10-bit tone divider, divisores 0/1 com saída constante alta no perfil SMS, frequências para divisores 2–1023, quatro atenuadores, canal de ruído, modos branco/periódico, divisores internos $10/$20/$40 ou clock do tom 2, LFSR SMS 16-bit com taps 0/3, divider /16, mixer mono e amostras PCM capturadas num buffer circular com limite/overflow.
- Controles SMS: estados ativos-baixos de P1/P2, seis botões digitais por jogador, portas $DC/$DD, espelhos pares/ímpares, saída e direção TH pelo registrador $3F, bloqueio dos acessos quando o bit 2 de $3E desabilita o chip, estados de reset e validação de entradas inválidas.
- VDP: VRAM de 16 KiB, CRAM de 32 bytes, comandos de dois bytes, prefetch de leitura, buffer de escrita, modos VRAM/CRAM, R0-R10, status flags, linha de interrupção de frame e integração Z80 OUT → portas $BE/$BF. Verifica sincronização da linha INT, desativação após leitura do status e renderização Mode 4 de fundo e sprites: 4 bitplanes, name table, flips, paletas, prioridade, scroll horizontal/vertical, locks, coluna esquerda, blanking, backdrop R7 separado de R8, CRAM→RGB, shape 256×192, SAT, terminador $D0, sprites 8×8/8×16, banco R6, perfis SMS1/SMS2 de magnificação, shift, máscara da primeira coluna, avaliação de overflow com display desligado, limite de oito por linha, rejeição do nono sprite na colisão, pixels transparentes, colisão e clipping fora da tela. Também verifica o backdrop por R7 (independente de R8), timings NTSC/PAL, VCounter, VINT na fase modelada, HINT no HBlank modelado, R10 $C0–$FF desabilitado e IRQ de raster sincronizada com Z80.
- ULA Z80 de 8 bits: ADD/ADC, SUB/SBC, CP, AND, XOR, OR, INC, DEC, DAA e rotações do acumulador RLCA/RRCA/RLA/RRA; verifica resultado, flags S/Z/Y/H/X/PV/N/C, carry preservado e casos de overflow/half-carry. A suíte percorre exaustivamente os pares de operandos de 8 bits para ADD/SUB, os 256 valores de A e combinações N/H/C para DAA, e os quatro tipos de rotação com ambos os valores de carry.
- Registradores Z80: pares primários/alternativos, bytes altos/baixos, IX/IY/WZ, EX AF, EXX, contador R, IFF1/IFF2, IM 0/1/2, contador de escritas explícitas de F (base do Q) e reset/snapshot.
- Executor Z80: instruções básicas de LD, ALU, INC/DEC, ADD HL,rr, saltos, chamadas/retornos, stack, RST, HALT, DI/EI, DAA, RLCA/RRCA/RLA/RRA, grupo CB completo (256 códigos: rotações, shifts, BIT, RES, SET), IN/OUT imediatos, ED inclui o mapa secundário de 256 bytes (IN/OUT (C), ADC/SBC HL,rr, pair loads, NEG, RETN/RETI, LD I/R/A, RRD/RLD, block transfer/compare/I/O, aliases IM e NOPs reservados); DD/FD inclui IX/IY pair loads/stores, add, INC/DEC, bytes altos/baixos, indexed displacement, stack, EX (SP), JP/LD SP, DDCB/FDCB e prefix chaining. Verifica os 256 opcodes CB, os 256 DDCB e os 256 FDCB, BIT (HL) com MEMPTR preexistente, tempos agregados, condições de repetição, endereços de porta distintos (INI/IND usam B original; OUTI/OUTD usam B decrementado), WZ/MEMPTR por família, a diferença de X/Y em BIT (HL) (latch anterior) versus BIT indexado (endereço efetivo), e o latch Q em SCF/CCF após CP, NOP, POP AF, EX AF,AF' e prefixos DD/FD. A suíte executa smoke-sweep nos 256 bytes ED, verifica os aliases de IM e varre as faixas reservadas como NOPs de dois bytes.

## Critério de aprovação

Os módulos retornam uma tabela com a função run e usam assert para falhar na primeira divergência. Uma suíte só deve ser marcada como aprovada depois que sua função run() terminar sem erro. CI de sintaxe não é, por si só, aprovação funcional.

O renderizador VDP produz fundo e sprites Mode 4 no modelo lógico de 192 linhas. Há relógio NTSC/PAL e flags VINT/HINT em offsets arredondados dentro da linha, mas o HCounter e os wait states reais ainda não são ciclo-a-ciclo; a CPU amostra a linha INT em fronteiras de instrução. Modos de altura estendida também estão pendentes. O executor Z80 mede T-states agregados por instrução; ele ainda não valida os sinais de barramento em cada M-cycle nem wait states. A compatibilidade com jogos reais exige testes adicionais de CPU, cartucho, VDP, áudio e temporização.

## Verificação automatizada

O workflow .github/workflows/luau-syntax.yml compila todos os arquivos Luau do projeto com luau-compile 0.749 e executa as 22 suítes com o interpretador Luau da mesma release, usando o harness descrito acima. Isso é um teste funcional do código determinístico do Core e dos adaptadores no runtime Luau, mas não é um teste de integração da Engine Roblox: apresentação, serviços, rede, EditableImage e áudio real ainda precisam de validação no Roblox Studio.
