# Gearsystem Core

Responsável pela emulação determinística do Master System.

## Implementação inicial

- Memory.lua: 8 KiB de RAM de trabalho em $C000-$DFFF, espelhada em $E000-$FFFF.
- SegaMapper.lua: leitura de ROM por bancos de 16 KiB, com os primeiros 1 KiB fixos no banco 0 e registradores Sega em $FFFC-$FFFF.
- Bus.lua: barramento de memória do Z80 que encaminha leituras da janela de cartucho e da RAM do sistema. Escritas nos registradores do mapper também permanecem visíveis na RAM espelhada.

## Limitações conhecidas

- O mapper cobre apenas o mapeamento padrão de ROM da Sega. RAM de cartucho, deslocamento de bancos, variantes do mapper e mappers de terceiros ainda não estão implementados.
- O barramento cobre somente o espaço de memória de 64 KiB. Portas de I/O Z80 são um espaço separado e serão implementadas em uma interface própria.
- Não existe CPU Z80 conectada ao barramento ainda.

## Componentes planejados

- CPU Z80 e temporização por ciclos T
- barramento, RAM, portas de I/O e interrupções
- cartucho, detecção de cabeçalho e mappers
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

Regra: este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.