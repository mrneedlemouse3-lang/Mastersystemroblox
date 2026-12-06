# Gearsystem World

Responsável pelas casas e sessões multiplayer.

Requisitos de domínio:
- cada casa possui sessão independente;
- P1 escolhe/inicia o jogo;
- P2 só ocupa o segundo controle quando o jogo oferece 2 jogadores;
- espectadores não ocupam slots;
- ao sair P2, apenas P2 é liberado;
- ao sair P1 com P2 presente, P2 é promovido sem reiniciar a sessão ou perder estado;
- servidor valida propriedade da sessão e comandos de entrada.

A camada World não executa CPU, VDP, áudio ou renderização.