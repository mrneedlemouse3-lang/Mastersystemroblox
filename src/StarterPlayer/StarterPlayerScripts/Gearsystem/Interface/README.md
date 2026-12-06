# Gearsystem Interface

A camada Interface é executada no cliente. Ela apresenta o frame de vídeo e encaminha ações do jogador; não deve ser responsável por rodar a emulação autoritativa.

## FrameSurface.lua

FrameSurface converte o frame lógico Mode 4 de 256×192 pixels (cada pixel é um índice 0–31 de CRAM) para RGBA e o apresenta em um EditableImage.

Exemplo de construção no cliente:

    local AssetService = game:GetService("AssetService")
    local surface, reason = FrameSurface.new({
        assetService = AssetService,
        imageLabels = { internalTVImageLabel, exteriorScreenImageLabel },
    })
    assert(surface, reason)

    local frame = machine.vdp:renderFrame()
    assert(surface:update(frame, machine.vdp))

Passe a mesma instância EditableImage para a TV interna e o telão externo através de imageLabels; a superfície cria um único buffer RGBA reutilizável, escreve um inteiro little-endian de 32 bits por pixel e faz uma única chamada WritePixelsBuffer por frame. Isso evita criar duas imagens mutáveis ou tentar atualizá-las separadamente no mesmo frame. Depois de encerrar a sessão, chame surface:destroy() para restaurar os conteúdos anteriores e liberar a imagem.

O código usa AssetService:CreateEditableImage({Size = Vector2.new(256, 192)}), Content.fromObject(image), buffer.create/writeu32 (little-endian RGBA) e EditableImage:WritePixelsBuffer. O AssetService pode devolver nil se o orçamento editável do dispositivo estiver esgotado. EditableImage possui limites de memória no cliente; o uso requer habilitar Mesh/Image APIs nas configurações de segurança da experiência. A Engine documenta limite de uma EditableImage atualizada por frame no display side; compartilhar a imagem entre os dois ImageLabels é intencional. Esses requisitos precisam ser confirmados no Roblox Studio e em dispositivos de baixo desempenho antes de afirmar suporte de produção. Referências oficiais: https://create.roblox.com/docs/reference/engine/classes/EditableImage e https://create.roblox.com/docs/reference/engine/libraries/buffer.

FrameSurface não assume nem cria TVs, SurfaceGuis ou modelos de casa; o bootstrap da experiência injeta os ImageLabels corretos. Os testes automatizados usam doubles para buffer e AssetService, validando conversão e ciclo de vida, mas não substituem execução na Engine Roblox.
