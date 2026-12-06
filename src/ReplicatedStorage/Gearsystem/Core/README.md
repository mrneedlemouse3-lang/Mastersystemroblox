# Gearsystem Core

Responsável pela emulação determinística do Master System.

Componentes planejados:
- CPU Z80 e temporização por ciclos T
- barramento, RAM, portas de I/O e interrupções
- cartucho, detecção de cabeçalho e mappers
- VDP e renderização de scanlines/frames
- PSG SN76489 e FM YM2413 opcional

**Regra:** este módulo não deve depender de Players, Workspace ou UI. Expor interfaces explícitas para entrada, vídeo e áudio.

Nenhum componente de hardware é considerado completo até possuir testes de instruções/flags/ciclos e testes de integração.