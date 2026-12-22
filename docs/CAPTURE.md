# SynKinect Studio 1.0 — Captura, recuperação e validação

## Escopo e evidência

Referência local usada para a primeira versão — Kinect-Remold.zip, SHA-256 ff4e5de556bbcb532add15c0ef46475f84311c69737887d66c0efab4aeedb9b2. O segundo ponto de comparação foi o fonte de Versao-1-Fluxo. A versão que rodava no computador quando o travamento ocorreu não foi identificada por hash. Os diffs entregues cobrem doze arquivos do núcleo e da captura, incluindo o novo Capture.pde. Não há perfil temporal do sensor físico ou prova de uma única causa da regressão.

| Evidência verificada no código | Efeito possível | Tratamento nesta etapa |
|---|---|---|
| SynKinectStudio.pde, ProcessingBlocks.pde e Modules.pde eram iguais nas duas referências. Cada openRgbd construía um KinectSource. A troca de aba encerrava a assinatura, e a calibração podia abrir outra. | Nova negociação e disputa pelo mesmo serviço. Esse risco já existia na referência. | Registro por chave de dispositivo, assinatura compartilhada e janela de reaproveitamento. |
| RgbdTransport.pde consultava HQ depois de abrir o canal de vídeo. A mudança da preferência com máscara ainda zerada podia acionar requestReconnect antes de subscribe. A consulta tinha até três rodadas e o transporte também repetia a abertura. | Fechamento da própria conexão e atraso antes do primeiro quadro. | Uma consulta de controle antes da assinatura no v1. O limite de leitura da consulta é independente. Falha usa a preferência disponível ou a resolução normal. O controle continua sendo uma operação separada de captura. |
| Eventos gerais de descoberta eram enviados aos módulos já inicializados. Um evento sem mudança de seleção podia fechar a câmera ou o áudio. | Renegociação sem mudança dos requisitos da assinatura. | Ignorar cadastro sem troca de endpoint na sessão de vídeo e preservar o áudio conectado. A perda de dados continua sujeita aos limites do transporte. |
| Entre a referência e Fluxo, a fila de pares e a drenagem no draw foram substituídas pelo par mais recente. O rastreamento passou da consulta a cada 2 ms para notificação com espera limitada, e ganhou prévia RGB independente. | Um leitor lento pode saltar pares. A prévia pode se mover antes da primeira profundidade válida. O diff por si só não prova deadlock. | Preservar a prévia, os cursores independentes e a leitura do par mais recente. Acrescentar uma fila limitada antes da decodificação por leitor. |
| O teste de profundidade calibrada foi relaxado em Fluxo. Ainda é necessário receber dados plausíveis para inferência. | Profundidade ausente ou nula continua sem produzir esqueleto. | A calibração estimada permanece com aviso. Nenhuma profundidade sintética é injetada em produção. |
| SpatialAudio.pde aninhava a repetição de abertura da camada de transporte dentro de outra repetição. Callbacks de gravação e monitoramento executavam na thread de entrada. | Recuperação demorada e atraso de um consumidor afetando os demais. | Uma tentativa por rodada e entrega assíncrona limitada por ouvinte. A análise espacial comum ainda executa no leitor. |

## Contratos implementados

- StudioServices injeta VideoConnector em CaptureRegistry. O registro mantém um CaptureSlot por registryKey. A consulta de controle HQ, o canal de áudio e plugins externos com acesso direto ao SDK não passam pelo canal físico de vídeo.
- Um worker de dispositivo lê o cabeçalho, valida o tamanho, recebe o corpo e publica o mesmo pacote para filas independentes. Cada leitor recebe cópia em seu próprio buffer. Não há conversão, inferência ou renderização sob a trava de distribuição. Descarte remove um pacote completo, nunca metade de um quadro.
- Assinaturas idênticas podem coexistir. No v1 um leitor somente de profundidade também pode filtrar uma assinatura que já inclua profundidade. Uma solicitação incompatível recebe erro recuperável enquanto outra estiver ativa. O pedido não interrompe o consumidor atual. Ao sair o último leitor, outra máscara aguarda o debounce e a saída do worker anterior. O fechamento do handle Windows pelo sistema continua assíncrono.
- KinectSource e SurveillanceSource consomem o contrato LocalTransport. RgbdTransport mantém a sincronização temporal, as filas de IR e os cursores de cada consumidor. BodyTracking usa sua própria etapa de inferência. O scanner conserva suas regras de reconstrução. A entrega de vídeo ao módulo não mede a apresentação na tela.
- SpatialAudioSessionRegistry mantém sessões de áudio por dispositivo. AudioDelivery mantém ordem por ouvinte, descarta o bloco pendente mais antigo sob saturação e cancela a fila no desligamento. Sob sobrecarga extrema, gravações podem ter lacunas. Investigar qualquer drop em gravação contínua.
- StudioModuleBase e o controlador preservam initialize, activateModule, deactivateModule e disposeModule. A seleção de abas é consolidada antes de desativar o módulo anterior. Uma inicialização que ficou obsoleta não ativa a aba. A troca usa o worker de ciclo de vida. Fechar a leitura acorda esperas e interromper o worker cancela a geração. Um handle aberto tardiamente no Windows é fechado se a chamada já expirou.

## Configuração e observabilidade

Arquivo data/studio/config/config.properties. CapturePolicy usa ConfigRules com valores tipados. A política é injetada na criação do slot. Reinicie o Studio após editar.

| Chave capture.* | Padrão | Limite ou significado |
|---|---:|---|
| queueFrames | 6 | 1 a 32 pacotes de vídeo por leitor, incluindo modalidades intercaladas |
| audioBlocks | 8 | 1 a 64 blocos por ouvinte |
| idleGraceMs | 650 | 0 a 10000 ms antes de liberar uma assinatura sem leitores |
| switchDebounceMs | 90 | 0 a 2000 ms para consolidar trocas |
| settingsTimeoutMs | 250 | 10 a 5000 ms para leitura da preferência HQ |
| retryBaseMs | 250 | 10 a 10000 ms |
| retryMaxMs | 4000 | da base a 60000 ms |
| retryLimit | 5 | 1 a 16 falhas até abrir o circuito |
| cooldownMs | 15000 | do máximo de retry a 300000 ms |
| stableMs | 2000 | 100 a 60000 ms de fluxo antes de zerar as falhas |

A abertura de vídeo e áudio usa uma tentativa de transporte por rodada. Falhas físicas confirmadas pelo distribuidor usam somente a espera do slot de vídeo. A política exponencial padrão espera 250, 500, 1000 e 2000 ms. A quinta falha abre o circuito por 15 segundos. Após a pausa, o próximo pedido testa a recuperação. Outra falha mantém o intervalo longo. O slot de vídeo mantém o limite mesmo se o leitor for recriado. Existem também temporizadores de recuperação locais para erros de seleção ou decodificação. O relógio de recuperação é monotônico.

Logs estruturados em chave=valor. module_active informa o tempo até o fim da ativação. capture_release mede desde a criação do leitor até a retirada do primeiro cabeçalho, FPS agregado dos pacotes retirados, descartes da fila, falhas físicas acumuladas do slot e mudanças incompatíveis. first_ms=-1 significa ausência de entrega. capture_failure registra o circuito. audio_release conta blocos recebidos e descartados pelo ouvinte. Compare o tempo de ativação, o primeiro cabeçalho e o primeiro desenho separadamente. A taxa agregada RGB + D não corresponde ao FPS de um único canal.

## Migração incremental que permanece

| Arquivos | Próxima mudança e critério de aceitação |
|---|---|
| Modules.pde, SynKinectStudio.pde | Preservar as fábricas existentes e o SDK. Trocar a chave de StudioModuleStateStore de classe para identificador de instância. Aceitar duas instâncias do mesmo módulo sem compartilhar interface, arquivo de saída ou estado de pausa. |
| ProcessingBlocks.pde, RgbdCore.pde, BodyTracking.pde | Injetar um contexto de sessão com cancelamento cooperativo, init/start/suspend/resume/stop/dispose idempotentes e contador por modalidade. Migrar os adaptadores de activate/deactivate sem mudar o SDK atual. |
| Capture.pde, RgbdProtocol.pde, Surveillance.pde | Negociar união de máscaras compatíveis conforme capacidades reais e permitir adaptação só depois de confirmar o novo contrato. Manter exclusão RGB/IR no v1. Partilhar decodificação somente quando formato, calibração e vida útil coincidirem. |
| CoreConfig.pde, SpatialAudio.pde, drivers e plugins | Migrar os limites locais de join, caminhos, buffers e defaults ainda dispersos para perfis tipados e injetáveis. Deixar constantes de layout binário no protocolo. Separar análise espacial do I/O e medir gravação contínua. |
| Scanner.pde, SensorCalibrationWindow.pde, Interactivity.pde, MotionCapture.pde | Medir tempo até o primeiro quadro apresentado, FPS por canal e percentis sob inferência, calibração e reconstrução reais. Garantir que o fechamento de uma instância não altere a outra. |

## Checklist de validação

### Executado no Windows

- [x] CaptureTests.java com conector sintético. Dois leitores simultâneos, 100 pacotes, um leitor parado, 94 descartes na fila de seis e nenhum salto no leitor rápido.
- [x] 100 reassinaturas compatíveis sem reabrir o sensor simulado, troca para IR-D, EOF, recuperação, cancelamento durante leitura e liberação ociosa. Quatro aberturas totais, pico de uma, zero abertas ao fim.
- [x] Relógio controlado para expiração do circuito e recuperação estável. Ouvinte de áudio bloqueado com dois blocos pendentes. Entrega dos blocos 1, 9 e 10, sete descartes e worker encerrado.
- [x] FlowTests.java com doze cenários de 1414, 1473, 1517 e v2, 1260 pares e 3000 blocos PCM. O relógio de entrada é virtual. Essa suíte chama os decodificadores diretamente. CaptureTests exercita o distribuidor separadamente.
- [x] StudioTests.java, test_project.py e Test-Release.ps1. Compilação Java contra as dependências dos pacotes Windows e Linux.

### Pendências de bancada por modelo e sistema operacional

- [ ] Cold start em dez execuções, com sensor conectado e com conexão tardia. Registrar p50 e p95 até primeiro RGB, primeiro depth plausível, primeiro desenho e primeiro esqueleto. Comparar com o ZIP de referência no mesmo hardware.
- [ ] Alternar 100 vezes scanner, interatividade, mocap e vigilância desarmada. Abrir calibração em paralelo. Confirmar que o último pedido prevalece, que a UI responde e que uma assinatura compatível não dispara falha física.
- [ ] Alternar RGB-D, IR-D, HQ e áudio conforme capacidades. Desconectar durante abertura, leitura e troca. Aguardar o circuito, reconectar e verificar que nenhum quadro anterior reaparece no novo dispositivo.
- [ ] Executar Fusion, Turntable e inferência sob carga, com gravação de áudio. Medir p95/p99 de apresentação, idade dos quadros, fila e lacunas PCM. Investigar crescimento contínuo ou descartes em gravação.
- [ ] Após aquecimento, amostrar handles, descritores, memória e threads antes e depois de dez lotes de 100 trocas. No Windows usar Get-Process e contagem de Handles/Threads. No Linux verificar /proc/PID/fd e /proc/PID/task. Esperar a janela ociosa e o encerramento dos workers. Reprovar crescimento sustentado ou captura remanescente após dispose.


## Auditoria complementar do vídeo e do armazenamento

### Evidência do ambiente

O JAR instalado na máquina coincidiu por SHA-256 com a entrega anterior. O log de câmera do Windows de 22/12/2026, entre 08h22 e 09h53, continha 209.928 erros de conclusão ISO 87 no vídeo, 204.953 na profundidade, 439 reconstruções do endpoint de profundidade e 448 encerramentos de transporte. Havia repetições no índice zero mesmo quando outros índices estavam disponíveis. Esses números contam mensagens de log. Eles não representam quadros perdidos nem indicam por si só o motivo inicial do erro USB.

### Alterações

- Kinect360RemoldCameraBridge.cpp e IsoSchedule.h. RGB, IR e depth drenam a fila circular pela ordem de envio. Uma falha na conclusão abandona a exigência de continuidade na nova submissão. Uma rejeição síncrona por parâmetro inválido com continuidade também permite uma tentativa sem essa condição. O limite de duas voltas consecutivas com erros evita o laço de reenvio e a gravação de uma mensagem por pacote. O watchdog de vídeo tenta rearmar o endpoint local antes de reiniciar a sessão física. A desativação do projetor encerra a agenda de profundidade ociosa. Não há alteração de resolução, firmware ou driver de áudio.
- O parâmetro ContinueStream restringe a janela de envio do WinUSB. Consultar [WinUsb_ReadIsochPipeAsap](https://learn.microsoft.com/en-us/windows/win32/api/winusb/nf-winusb-winusb_readisochpipeasap). A hipótese de atraso de agendamento exige verificação em hardware.
- Capture.pde, RgbdTransport.pde e Surveillance.pde. O transporte informa a falha ao leitor para evitar a espera duplicada. O leitor RGB-D usa o payload imutável publicado, reduzindo cópias de cor e profundidade. A vigilância conserva um buffer privado para as conversões que modificam os bytes.
- BodyTracking.pde, RgbdCore.pde e SynSkeletonOnnx.pde. A prévia tem uma caixa de entrada que retém apenas a última imagem. O modelo e a prévia compartilham a decodificação de cor de cada quadro. Os pixels compartilhados não voltam ao conjunto de buffers graváveis. O agendamento de prévia mantém a fase fracionária e o limite de configuração passou de 15 para 30 Hz nos dois módulos de corpo.
- Os modelos v1 compartilham o serviço Windows. No v2 e no Linux as alterações desta etapa abrangem o Studio e o empacotamento. Os serviços nativos desses ambientes não receberam a alteração WinUSB do v1.

### Pastas e instalação

O Windows instalado usa `%ProgramFiles%/Kinect Remold/UserData/<conta>/`. O instalador dá acesso de modificação à conta de instalação somente na sua pasta de dados. Se a elevação for realizada com credenciais de outra pessoa, o administrador deve provisionar a pasta da conta que executa o Studio. O Linux instalado usa `/opt/kinect-remold/UserData/<conta>/`. O instalador move a árvore de dados na atualização e a preserva separadamente na desinstalação. O uso portátil cria `UserData` junto ao executável do Studio. A opção de JVM `kinect.remold.userData` permanece disponível.

| Conteúdo | Caminho relativo |
|---|---|
| Vigilância | surveillance/recordings |
| Áudio capturado | microphones/recordings |
| Movimento BVH | mocap/recordings |
| Exportações do scanner | scanner/exports |
| Perfis de calibração | core_rgbd/calibration |
| Saídas de plugins | modules |
| Diagnósticos do Studio | studio/logs |

Pastas explicitamente escolhidas continuam prioritárias. Os dados antigos em AppData ou XDG não foram copiados, apagados nem movidos. Para reutilizar uma calibração antiga, copie o arquivo .depthcal do mesmo sensor para a pasta correspondente com o Studio fechado. Os logs do serviço, cache de compilação, componentes do Windows e preferências de usuário mantêm seus mecanismos próprios.

### Testes

- 94 verificações Java, nove testes de projeto, testes de distribuição, descarte de quadros, recuperação e cancelamento e cenários simulados do instalador Windows. O teste de troca de imagem confirma que gravações externas à imagem permanecem e que os dados portáteis não são copiados para a instalação.
- IsoScheduleTest.cpp verificou 10.000 escolhas de índice, falha repetida no primeiro índice e o limite de novas tentativas. Teste da política em C++, sem alegar tráfego USB físico.
- Cada uma das duas rodadas de FlowTests simulou 1.260 conjuntos de vídeo e 3.000 blocos PCM. Na primeira rodada, no perfil 1414 RGB-D, uma chamada de vídeo e duas de áudio excederam seus intervalos. Máximos de 42,788 ms e 54,494 ms nesse cenário. A repetição registrou zero excedentes. O tempo não inclui apresentação ou USB.
- Inf2Cat sem erros ou avisos. Catálogo de desenvolvimento da câmera verificado com SignTool contra INF e EXE. Hash SHA-256 do novo Kinect360RemoldCameraBridge.exe em x64 — 3BEDA092CBE9EF463A562D80248A4216D727AA64157DEAF688FFD3208092A11D.
- Para aplicar a alteração nativa use setup.cmd da nova distribuição com o Studio fechado, inclusive se o número da versão for igual. Executar apenas o JAR não altera o serviço. Comparar o hash do executável do serviço instalado e verificar se o log deixa de registrar a sequência de erros. Manter os testes físicos do checklist, inclusive o ensaio de troca sob carga. Não trocar manualmente arquivos do DriverStore.
