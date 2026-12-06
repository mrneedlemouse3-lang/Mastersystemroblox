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

O contrato atual é dividido em três módulos sem dependência de serviços Roblox:

- Memory.lua implementa apenas a RAM de trabalho e seu espelhamento.
- SegaMapper.lua implementa seleção de bancos ROM de 16 KiB e retém o byte escrito em $FFFC.
- Bus.lua encaminha leituras para cartucho ou RAM e encaminha escritas do cartucho; na faixa de RAM, também grava no espelho de memória.

### Limitações explícitas

Esta é uma primeira camada de acesso à memória, não um subsistema de cartucho completo. A RAM de cartucho e os demais efeitos dos bits de $FFFC, mappers alternativos, portas I/O, BIOS, interrupções e regras específicas de placas ainda não estão implementados. O banco selecionado é reduzido ao número de bancos disponíveis; isso é apropriado para imagens com contagem de bancos em potência de dois, mas precisa de validação adicional para tamanhos incomuns e hardware de decodificação parcial.

## Regras de engenharia

- Core não depende de serviços Roblox quando isso puder ser evitado; relógio, áudio e vídeo devem ser abstraídos.
- World não implementa instruções Z80 nem renderização.
- Interface não decide autoridade de jogador ou propriedade de sessão.
- Comportamento determinístico deve ser coberto por testes antes de alegar compatibilidade com jogos reais.
- EditableImage, áudio e limites de memória/desempenho devem ser validados cedo no Roblox Studio, inclusive em dispositivos móveis.

## Estado deste commit

O núcleo agora possui RAM de trabalho, barramento de memória inicial e paginação ROM pelo mapper Sega padrão, além de testes sintéticos para essas funções. Ainda não contém CPU Z80, RAM de cartucho completa, VDP fiel a ciclos, áudio integrado funcional ou compatibilidade comprovada com ROMs reais. Não distribuir ROMs comerciais; somente conteúdo próprio, de domínio público ou devidamente licenciado.

## Licenciamento

Antes de incorporar ou adaptar código do projeto Gearsystem upstream, revisar e cumprir a GPL-3.0 e preservar avisos de copyright. Não copiar código de terceiros sem registrar origem e licença. Definir explicitamente a licença final deste repositório antes de distribuir builds.