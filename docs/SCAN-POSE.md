# SynKinect Studio 1.0 — Auditoria de captura, scanner e pose

## Conclusões e limites da comparação

Comparei os arquivos do Kinect-Remold.zip com a revisão anterior e com o código desta entrega. As causas abaixo são mecanismos identificados no código e em ensaios sintéticos no Windows. O teste não reproduz todo o ambiente USB, GPU e óptica do equipamento do usuário.

### Nuvem congelada

O caminho original já dependia da aceitação de geometria. Na revisão anterior, o início preservava a imagem anterior, desativava a detecção em repouso e a publicação dependia de chegar ao fim de processScanFrame. O retorno por alvo ainda instável, movimento do sensor, poucos pontos, ICP inválido ou volume insuficiente deixava a mesma nuvem na tela. A publicação imediata de cada quadro-chave do original também havia sido substituída por uma janela de 120 ms. Os testes antigos contavam quadros-chave sem verificar se a nuvem exibida mudava.

Em Scanner.pde, ScanLiveView recebe o par mais recente em uma fila com um único item pendente. Usa os raios da calibração atual, orçamento de pontos e registro RGB próprios. O processamento do alvo, o ICP e o arquivo de quadros-chave continuam separados. A fila de reconstrução substitui o item pendente e preserva o quadro em processamento. Reset invalida publicações antigas por geração. A interface ainda retira o par do transporte a cada draw, portanto um bloqueio do próprio renderizador continua capaz de reduzir a taxa de entrada.

Em ScannerUI.pde, durante Scan aparece a profundidade atual em coordenadas da câmera. A prévia pode incluir fundo. Pausa permite inspecionar os pontos registrados, caso existam. Uma nuvem em movimento por si só não garante uma malha. Confira quadros-chave e a mensagem de rastreamento. Sem novas vistas válidas, o contador de quadros-chave pode ficar parado. A captura não depende de um perfil personalizado de calibração. A geometria básica do sensor continua necessária.

CorePointCloud.pde remove a composição antiga de pontos transitórios sobre o acumulado. CoreConfig.pde e data/scanner/config/config.properties controlam a cadência de prévia, com intervalo padrão de 50 ms. A resolução de entrada e o arquivo de reconstrução são independentes desse intervalo.

### Latência do esqueleto

BodyTracking.pde exibia o RGB mais recente e a última pose concluída separadamente. A inferência das mãos fazia parte do caminho crítico. Em um ensaio intermediário com as duas mãos já em lote, a mediana dessa etapa síncrona foi de 109,94 ms em 20 amostras. O filtro temporal também atrasava movimentos rápidos.

RgbdTransport.pde registra a chegada do depth pelo relógio monotônico do host. BodyTracking.pde mantém um único item pendente e publica a pose com referência ao RGB usado pelo modelo. Interactivity.pde e MotionCapture.pde usam o mesmo pacote na atualização. O parâmetro tracking.syncPreviewMs limita apenas o uso da imagem RGB pareada. Passados 120 ms desde a chegada do depth, a prévia volta ao vídeo ao vivo e a pose permanece elegível. tracking.poseHoldMs limita o tempo desde a publicação do resultado, por padrão 350 ms. Uma nova pose sem rastreamento substitui imediatamente a anterior. O limite transport.streamStaleMs também vale desde a entrada e evita reativar uma pose de uma fonte já expirada. O tempo de chegada exclui exposição, transporte anterior à leitura e exibição pelo monitor. O relógio do sensor é usado para intervalos entre observações. Skeleton.pde prepara os segmentos válidos e seus limites uma vez por pose. Os pontos distantes evitam cálculos de projeção sobre cada osso. A amostragem e a resolução de entrada foram mantidas.

### Mãos

O modelo RTMPose estava presente. A inferência dependia de uma pose corporal aceita e a validação passou de uma transformação sigmoide permissiva no original para um corte direto de 0,30, busca local estreita e exigência simultânea de oito pontos. Isso podia suprimir mãos parciais. O modelo produziu picos espúrios nas bordas até em RGB uniforme. Rejeitar bordas e exigir apoio de profundidade continua necessário. Não foi possível atribuir a perda observada a uma única condição sem gravação real do sensor.

SynSkeletonOnnx.pde usa os nomes simcc_x e simcc_y do modelo e executa as mãos em um trabalhador separado. Um lote cobre os pulsos observados, com apenas um próximo lote pendente. Um novo lote pode substituir um antigo antes do início. A junção exige a mesma geração, identidade, lado e dimensões, além de limites de idade e distância do pulso. Os picos anteriores são mapeados no recorte atual e precisam de profundidade local atual. Os pontos são marcados como inferidos. Em movimento rápido podem desaparecer temporariamente. O desenho 3D continua exigindo âncora corporal. Os pontos dos dedos não constituem um classificador de gestos.

Em data/skeleton/config/config.properties, tracking.handsEnabled ativa o modelo RGB e tracking.handModel define o caminho. O redimensionamento do recorte usa interpolação bilinear. O padrão aceita picos a partir de 0,14 e exige quatro pontos próximos ao pulso, ao menos uma âncora e dispersão espacial mínima. Sem duas âncoras, o centro da mão é uma estimativa de menor confiança pelos pontos aceitos. A contagem indica pontas localizadas, sem classificar se o dedo está estendido. O círculo laranja representa o centro estimado e os pontos laranja representam observações individuais.

A busca usa um recorte de 0,37 m, tolerância de 300 mm na profundidade e distância máxima de 0,22 m ao pulso para pontos aceitos. A associação entre quadros admite movimento do pulso de até 0,26 m e idade máxima de 550 ms. Esses limites são tolerâncias, não esperas. Aumentá-los pode elevar os falsos positivos. O mesmo resultado pode ser reaplicado à profundidade atual dentro desse intervalo.

### Continuidade do corpo e referência da janela

A detecção admite tronco parcial com os dois ombros e cabeça ou cotovelo. O mínimo corporal é 0,14 e o do pulso é 0,10. A previsão curta de membros tem limite de 260 ms. A identidade pode ser recuperada durante 450 ms mediante proximidade espacial. Somente os ombros podem sustentar o rastreamento nesse intervalo após aquisição. Um quadro sem corpo não cria uma pose. Os requisitos de segurança para controlar o mouse continuam separados.

A escala ortográfica depende das dimensões do painel e do campo métrico configurado. Braços, pés e dedos não alteram o zoom. Extremos fora do campo podem ficar cortados. A referência usa a mediana da nuvem na região do tórax e um filtro temporal por quadro com zona morta de 12 mm. Com menos de nove amostras utiliza o centro do tronco. A resposta padrão é 150 ms e acelera com deslocamentos maiores. O Z representa a superfície do tronco na região central. Alterar a configuração view.torsoRadiusM modifica a meia largura da região. As posições das articulações exportadas continuam no espaço métrico da câmera.

Use RGB-D para MoveNet e RTMPose. O modelo opcional de profundidade isolada SynSkeleton.onnx não está incluído. No Kinect One, a projeção com parâmetros nativos é aproximada quando faltam os parâmetros completos entre as câmeras.

## Diagnóstico operacional

Os eventos pipeline_state e pipeline_rates identificam instância e módulo. O scanner reporta IDLE, PROCESSING, SCANNING, PAUSED ou ERROR. A fase é derivada dos indicadores da sessão. O erro isolado de processamento é registrado e pode ser substituído pelo estado normal no quadro seguinte. No modo corporal, PAIRED indica RGB pareado, TRACKED_LIVE indica uma pose válida junto ao vídeo ao vivo e LIVE indica a prévia sem pose rastreada. solve_ms mede o tempo desde a entrada do depth até a publicação. O intervalo padrão é de 2 segundos e pode ser configurado pela propriedade Java synkinect.metrics.ms.

- capture_fps mede quadros de profundidade recebidos pelo serviço. process_fps mede entradas de reconstrução ou saídas do processador corporal, inclusive resultados sem pessoa. render_fps conta chamadas de apresentação, inclusive repetições.
- drops mede substituições na fila principal. preview conta publicações da nuvem ao vivo. keyframes conta geometria aceita. errors conta falhas no processamento do scan.
- inference_ms mede o caminho do modelo corporal RGB. age_ms acompanha a idade da pose em tela desde o recebimento do depth. hand_ms mede o último lote. hand_runs e hand_drops permitem acompanhar execução e saturação. hands conta aplicações de mãos aceitas, inclusive reutilizações dentro da validade.

## Verificação reproduzível

Na raiz do projeto, com Java 17 do Studio e PowerShell, execute os testes de scanner e temporização em uma pasta de saída nova. Os testes não usam a câmera.

~~~powershell
$base = Resolve-Path binaries/windows/applications/SynKinectStudio
$out = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
& "$base/runtime/bin/javac.exe" -encoding UTF-8 -cp "$base/app/*" -d $out.FullName tests/ScanPoseTests.java tests/LatencyProbe.java tests/PosePresentationTests.java
foreach ($test in 'PosePresentationTests','ScanPoseTests','LatencyProbe') {
  & "$base/runtime/bin/java.exe" "-Dsynkinect.app.home=$base" -Xmx768m -cp "$($out.FullName);$base/app/*" $test
}
~~~

ScanPoseTests usa superfícies sintéticas nos perfis 1414, 1473, 1517 e v2. Bloqueia a reconstrução, envia três profundidades distintas pelo consumidor de pares, verifica as coordenadas entregues à viewport, a substituição de pendências e a separação do arquivo. Exercita pausa, retomada, reset e profundidade vazia em Fusion e Turntable. As duas exceções injected bad frame são intencionais. Verifica também expiração, oclusão, pose sentada, lote ONNX vazio, picos SimCC sintéticos válidos e encerramento repetido do trabalhador de mãos.

LatencyProbe usa RGB uniforme, um plano de profundidade 640 × 480 e articulações sintéticas. Inclui MoveNet, construção do índice projetado, pose, envio e junção de mãos e nuvem corporal. Usa cinco ciclos de aquecimento e vinte amostras. A projeção é forçada para simular um corpo presente. A medição exclui captura USB, sincronizador real, parte da preparação da sessão e desenho. É uma referência local de custo de processamento.

## Checklist físico antes da publicação

- [ ] Abrir a frio e alternar os módulos rapidamente. Conferir primeiro par RGB-D, IR-D, áudio e recuperação após perda de USB.
- [ ] Iniciar Scan com alvo estável e antes da estabilização. Mover o alvo, ocultá-lo e reintroduzi-lo. Confirmar nuvem ao vivo, mensagem de rejeição e progresso de quadros-chave com vistas novas.
- [ ] Em Fusion mover o sensor lentamente. Em Turntable manter o sensor fixo e girar o objeto. Pausar, conferir geometria registrada, retomar, gerar Mesh e HQ e validar exportação.
- [ ] Gravar uma referência externa de movimentos rápidos e comparar vídeo, esqueleto e relógio. Conferir age_ms, process_fps, render_fps e quedas sob carga.
- [ ] Em RGB-D verificar mãos esquerda e direita, oclusão, troca de pessoa, sentado e em pé, bordas e mudança de distância. Medir falsos positivos e tempo até retomar os dedos.
- [ ] Repetir alternâncias e sessão prolongada. Monitorar memória privada, memória nativa do ONNX, handles, threads, filas e FPS. Confirmar estabilização após encerrar e reabrir o Studio.
- [ ] Repetir em Windows e Linux com cada câmera física. Os testes sem janela não validam OpenGL nem a precisão de um escaneamento real.

## Registro da revisão de mãos e enquadramento

- ScanPoseTests passou em 20 cenários, incluindo 60 quadros por perfil com ombros oscilando, braços intermitentes e nuvem fixa com pontos espúrios. A escala ficou constante, a leitura permaneceu a 1,50 m e acompanhou a mudança para 1,80 m. Foram exercitadas a manutenção e a perda da identidade, a mão parcial com uma âncora, uma imagem vazia e picos concentrados num único ponto.
- PosePresentationTests passou em seis combinações de módulo e atraso. StudioTests passou em 94 verificações e os nove testes Python passaram. CaptureTests exercitou 100 trocas compatíveis. O pacote mantém os drivers e o scanner da revisão anterior.
- LatencyProbe mediu 38,13 ms de mediana e 55,71 ms no percentil 95 no caminho corporal. O último lote de mãos levou 131 ms. O teste de fluxo final não excedeu o tempo previsto em 1.260 quadros e 3.000 blocos de áudio. Uma execução anterior à mudança de interpolação registrou três excessos de vídeo e seis de áudio. São ensaios locais com relógio virtual de envio.
- HandPhotoTests usou a [foto pública pointing_up.jpg](https://storage.googleapis.com/mediapipe-assets/pointing_up.jpg) do [conjunto de testes do MediaPipe](https://github.com/google-ai-edge/mediapipe/blob/master/mediapipe/tasks/python/test/vision/hand_landmarker_test.py). O arquivo não está redistribuído. O teste fornece pulso, cotovelo e profundidade plana. O modelo RTMPose incluído detectou 21 pontos e localizou o indicador em seis combinações de RGB 640 × 480 e 1920 × 1080 com distâncias simuladas de 1,20, 2 e 3 m. Antes da interpolação, o caso 640 × 480 a 3 m perdeu a mão. O resultado não equivale à aquisição automática de pulso pelo MoveNet, avaliação de precisão em profundidade real ou ensaio com diferentes pessoas.

Para repetir o teste fotográfico, salve a imagem original como pointing_up.jpg na raiz, compile os testes acima e execute os comandos seguintes. O SHA-256 da imagem de referência é ecf8ca2611d08fa25948a4fc10710af9120e88243a54da6356bacea17ff3e36e.

~~~powershell
& "$base/runtime/bin/javac.exe" -encoding UTF-8 -cp "$($out.FullName);$base/app/*" -d $out.FullName tests/HandPhotoTests.java
& "$base/runtime/bin/java.exe" "-Dsynkinect.app.home=$base" -cp "$($out.FullName);$base/app/*" HandPhotoTests pointing_up.jpg
~~~
