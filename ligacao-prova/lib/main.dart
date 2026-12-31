// Prova do motor de ligação do Conectela: microfone, tela e som, sem navegador e sem rede externa.
// Uma conexão envia e a outra recebe, dentro do próprio programa.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/event_channel.dart';

const verde = Color(0xFF0E9F6E), painel = Color(0xFF24252B);

void main() => runApp(MaterialApp(
    title: 'Conectela Ligação (teste)',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF18191E),
        colorScheme: const ColorScheme.dark(primary: verde, surface: painel)),
    home: const Prova()));

class Prova extends StatefulWidget {
  const Prova({super.key});
  @override
  State<Prova> createState() => _ProvaState();
}

class _ProvaState extends State<Prova> {
  final _video = RTCVideoRenderer();
  RTCPeerConnection? _envia, _recebe, _motor;
  MediaStream? _voz, _tela;
  MediaStreamTrack? _vozRecebida;
  List<MediaDeviceInfo> _mics = [], _saidas = [];
  String? _mic, _saida;
  // Desligado de fábrica: medido em 31/12/2026, a voz limpa sai melhor sem filtro.
  bool _semRuido = false, _meOuvir = false, _ocupado = false;
  String _erro = '', _medidas = '';
  Timer? _relogio;
  AppLifecycleListener? _aoSair;

  @override
  void initState() {
    super.initState();
    // Fechar a janela com a ligação aberta quebra o programa: desliga antes, sem prender a janela.
    _aoSair = AppLifecycleListener(onExitRequested: () async {
      _relogio?.cancel();
      try {
        await _desligar().timeout(const Duration(seconds: 3));
      } catch (_) {
        // Fecha assim mesmo.
      }
      return AppExitResponse.exit;
    });
    _tentar(() async {
      await _registrarMotor();
      await _video.initialize();
      final d = await navigator.mediaDevices.enumerateDevices();
      _mics = d.where((x) => x.kind == 'audioinput').toList();
      _mic = _mics.isEmpty ? null : _mics.first.deviceId;
      _saidas = d.where((x) => x.kind == 'audiooutput').toList();
      await _parearSaida();
    });
    _relogio = Timer.periodic(const Duration(seconds: 1), (_) => _medir());
  }

  @override
  void dispose() {
    _aoSair?.dispose();
    _relogio?.cancel();
    _desligar();
    _video.dispose();
    super.dispose();
  }

  // Só para teste: com CONECTELA_LOG=arquivo, grava ali o que o motor diz sobre o som.
  Future<void> _registrarMotor() async {
    final caminho = Platform.environment['CONECTELA_LOG'];
    if (caminho == null) return;
    final arquivo = File(caminho);
    final som = RegExp('audio|aec|record|captur|SamplesPerSec|playout|hevc|h\\.?265|SetOutputType|SetInputType', caseSensitive: false);
    FlutterWebRTCEventChannel.instance.handleEvents.stream.listen((d) {
      final linha = '${d['onLogData']?['data'] ?? ''}';
      if (som.hasMatch(linha)) arquivo.writeAsStringSync(linha, mode: FileMode.append);
    });
    await WebRTC.initialize(options: {'logSeverity': 'verbose'});
  }

  // Só para teste: anota codec, taxa e quadros, e a cada 5 s guarda o quadro recebido em %TEMP%\captureFrame.png.
  Future<void> _anotarVideo(RTCPeerConnection recebe) async {
    final caminho = Platform.environment['CONECTELA_LOG'];
    if (caminho == null || _tela == null) return;
    for (final r in [...await _envia!.getStats(), ...await recebe.getStats()]) {
      if (!r.type.endsWith('bound-rtp') || r.values['kind'] == 'audio' || r.type.startsWith('remote')) continue;
      File(caminho).writeAsStringSync('VIDEO ${DateTime.now()} ${r.type} ${r.values}\n', mode: FileMode.append);
    }
    if (DateTime.now().second % 5 == 0) await _video.srcObject?.getVideoTracks().first.captureFrame();
  }

  Future<void> _tentar(Future<void> Function() acao) async {
    if (_ocupado) return;
    setState(() {
      _ocupado = true;
      _erro = '';
    });
    try {
      await acao();
    } catch (e) {
      _erro = 'Não funcionou: $e';
    }
    if (mounted) setState(() => _ocupado = false);
  }

  Future<void> _soltar(MediaStream? s) async {
    for (final t in s?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop();
    }
    await s?.dispose();
  }

  Future<void> _fecharConexao() async {
    _video.srcObject = null;
    _vozRecebida = null;
    final antigas = [_envia, _recebe];
    _envia = _recebe = null;
    for (final pc in antigas) {
      // Nesta ordem: dispose() solta as faixas e close() tira a conexão do motor.
      await pc?.dispose();
      await pc?.close();
    }
  }

  Future<void> _desligar() async {
    await _fecharConexao();
    await _soltar(_voz);
    await _soltar(_tela);
    _voz = _tela = null;
    final motor = _motor;
    _motor = null;
    await motor?.dispose();
    await motor?.close();
  }

  Future<void> _conectar() async {
    await _fecharConexao();
    final a = await createPeerConnection({}), b = await createPeerConnection({});
    _envia = a;
    _recebe = b;
    final paraA = <RTCIceCandidate>[], paraB = <RTCIceCandidate>[];
    var pronto = false;
    final ligou = Completer<void>();
    a.onConnectionState = (e) {
      if (e == RTCPeerConnectionState.RTCPeerConnectionStateConnected && !ligou.isCompleted) ligou.complete();
    };
    a.onIceCandidate = (c) => pronto ? b.addCandidate(c) : paraB.add(c);
    b.onIceCandidate = (c) => pronto ? a.addCandidate(c) : paraA.add(c);
    b.onTrack = (e) async {
      if (e.track.kind == 'video') {
        _video.srcObject = e.streams.first;
      } else if (e.streams.first.id == _voz?.id) {
        _vozRecebida = e.track;
      }
      await _volumes();
      if (mounted) setState(() {});
    };
    // A voz por último: o som da tela grava "sem anti-ruído" para o motor inteiro.
    for (final s in [_tela, _voz]) {
      for (final t in s?.getTracks() ?? <MediaStreamTrack>[]) {
        await a.addTrack(t, s!);
      }
    }
    await _preferirPlacaDeVideo(a);
    await _negociar(a, b);
    try {
      await _qualidadeDaTela(a);
    } catch (e) {
      // A voz não pode cair junto com a imagem.
      _erro = 'A tela pode sair borrada: $e';
    }
    pronto = true;
    for (final c in paraA) {
      await a.addCandidate(c);
    }
    for (final c in paraB) {
      await b.addCandidate(c);
    }
    await ligou.future.timeout(const Duration(seconds: 10));
  }

  // H265 usa a placa de vídeo. Quem não tiver suporte cai sozinho para o próximo da lista.
  Future<void> _preferirPlacaDeVideo(RTCPeerConnection pc) async {
    final nome = 'video/${Platform.environment['CONECTELA_CODEC'] ?? 'H265'}'.toLowerCase();
    for (final t in await pc.getTransceivers()) {
      if (t.sender.track?.kind != 'video') continue;
      final todos = (await getRtpSenderCapabilities('video')).codecs ?? [];
      bool preferido(RTCRtpCodecCapability c) => c.mimeType.toLowerCase() == nome;
      await t.setCodecPreferences([...todos.where(preferido), ...todos.where((c) => !preferido(c))]);
    }
  }

  // De fábrica o motor limita a 2,5 Mbps e encolhe a imagem: em 31/12/2026 chegou em 320x180.
  Future<void> _qualidadeDaTela(RTCPeerConnection pc) async {
    for (final s in await pc.getSenders()) {
      if (s.track?.kind != 'video') continue;
      final p = s.parameters..degradationPreference = RTCDegradationPreference.MAINTAIN_RESOLUTION;
      for (final e in p.encodings ?? <RTCRtpEncoding>[]) {
        // O plugin devolve zero ou vazio no que não foi definido, e o motor recusa esses valores de volta.
        e
          ..maxBitrate = 20000000
          ..maxFramerate = 60
          ..numTemporalLayers = 1
          ..scalabilityMode = null
          ..scaleResolutionDownBy = 1.0;
      }
      if (!await s.setParameters(p)) throw 'o motor recusou a qualidade da tela';
    }
  }

  // O motor nasce com o tira-eco do Windows, que capta em 16 kHz, e só o solta com o microfone fechado.
  // Uma conexão descartável faz isso antes da ligação; feito nela, o receptor atrasaria a voz.
  Future<void> _prepararMotor() async {
    if (_motor != null) return;
    await _fecharConexao();
    // Parada e aberta até o fim: sem nenhuma conexão, o motor recomeça do zero.
    final motor = await createPeerConnection({});
    // Sem a tela aqui: o som dela manteria o microfone aberto.
    final tela = _tela;
    _tela = null;
    try {
      _voz = await _abrirMicrofone(false);
      await _conectar();
      for (final t in _voz!.getAudioTracks()) {
        t.enabled = false;
      }
      await _negociar(_envia!, _recebe!);
      _motor = motor;
    } finally {
      await _fecharConexao();
      await _soltar(_voz);
      _voz = null;
      _tela = tela;
      if (_motor == null) {
        await motor.dispose();
        await motor.close();
      }
    }
    // Ao nascer, o motor também volta para a saída padrão do Windows.
    final saida = _saida;
    if (saida != null) await _usarSaida(saida);
  }

  Future<MediaStream> _abrirMicrofone(bool semRuido) => navigator.mediaDevices.getUserMedia({
        'audio': {
          'noiseSuppression': semRuido,
          // Medido em 31/12/2026 em 90 palavras: só ruído, 82 entendidas; com eco e volume juntos, 42.
          // O tira-eco apaga a voz de quem está se ouvindo.
          'echoCancellation': false,
          'autoGainControl': false,
          if (_mic != null)
            'optional': [
              {'sourceId': _mic}
            ]
        },
        'video': false
      });

  Future<void> _negociar(RTCPeerConnection a, RTCPeerConnection b) async {
    await a.setLocalDescription(await a.createOffer());
    // O volume e a foto são procurados pelo id da faixa, primeiro nas locais: a recebida precisa de outro id.
    final oferta = (await a.getLocalDescription())!;
    var sdp = oferta.sdp!;
    for (final s in [_voz, _tela]) {
      for (final t in s?.getTracks() ?? <MediaStreamTrack>[]) {
        sdp = sdp.replaceAll(t.id!, 'r-${t.id}');
      }
    }
    await b.setRemoteDescription(RTCSessionDescription(sdp, oferta.type));
    await b.setLocalDescription(await b.createAnswer());
    // De fábrica a voz vai em 32 kbps e perde agudos; medido em 31/12/2026, 96 kbps preserva.
    final resposta = (await b.getLocalDescription())!;
    await a.setRemoteDescription(RTCSessionDescription(
        resposta.sdp!
            .replaceAll('useinbandfec=1', 'useinbandfec=1;maxaveragebitrate=96000')
            // Só a linha do H265 tem tier-flag: começa em 4 Mbps em vez de 300 kbps, para não abrir borrado.
            .replaceAllMapped(RegExp(r'a=fmtp:.*tier-flag=\d+'), (m) => '${m[0]};x-google-start-bitrate=4000'),
        resposta.type));
  }

  // O som da tela fica mudo aqui porque ele já sai na caixa deste mesmo PC. Só o teste o liga.
  Future<void> _volumes() async {
    final voz = _vozRecebida;
    if (voz != null) await Helper.setVolume(_meOuvir ? 1 : 0, voz);
    for (final t in _video.srcObject?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      await Helper.setVolume(Platform.environment['CONECTELA_SOM_TELA'] == null ? 0 : 1, t);
    }
  }

  // Começa pela saída do mesmo aparelho do microfone. Sem par, fica a de comunicação do Windows.
  Future<void> _parearSaida() async {
    for (final m in _mics.where((m) => m.deviceId == _mic)) {
      final i = m.label.indexOf('(');
      if (i < 0) continue;
      for (final s in _saidas.where((s) => s.label.endsWith(m.label.substring(i)))) {
        return _usarSaida(s.deviceId);
      }
    }
  }

  Future<void> _usarSaida(String id) async {
    await Helper.selectAudioOutput(id);
    _saida = id;
  }

  Future<void> _ligarMicrofone() async {
    await _soltar(_voz);
    _voz = null;
    await _prepararMotor();
    _voz = await _abrirMicrofone(_semRuido);
    await _conectar();
  }

  Future<void> _transmitir() async {
    if (_tela != null) {
      await _soltar(_tela);
      _tela = null;
      return _conectar();
    }
    // As miniaturas chegam depois da lista, por aviso.
    final fotos = ValueNotifier<Map<String, Uint8List>>({});
    final escuta = desktopCapturer.onThumbnailChanged.stream.listen((f) {
      if (f.thumbnail != null) fotos.value = {...fotos.value, f.id: f.thumbnail!};
    });
    DesktopCapturerSource? fonte;
    try {
      final fontes = await desktopCapturer.getSources(
          types: [SourceType.Screen, SourceType.Window],
          thumbnailSize: ThumbnailSize(320, 180));
      if (!mounted) return;
      fonte = await showDialog<DesktopCapturerSource>(
          context: context, builder: (_) => _Escolher(fontes, fotos));
    } finally {
      await escuta.cancel();
    }
    if (fonte == null) return;
    _tela = await navigator.mediaDevices.getDisplayMedia({
      'video': {
        'deviceId': {'exact': fonte.id},
        'mandatory': {'frameRate': 60.0}
      },
      'audio': true
    });
    await _conectar();
  }

  Future<void> _medir() async {
    final pc = _recebe;
    var texto = 'Memória: ${ProcessInfo.currentRss ~/ (1024 * 1024)} MB';
    if (pc != null) {
      try {
        for (final r in await pc.getStats()) {
          final v = r.values;
          if (r.type == 'inbound-rtp' && v['kind'] == 'video') {
            texto += '   Tela: ${v['frameWidth']}x${v['frameHeight']}, ${v['framesPerSecond'] ?? 0} quadros';
          }
        }
        await _anotarVideo(pc);
        // Medido em quem envia: o nível de quem recebe zera junto com o volume.
        final minhas = _voz?.getAudioTracks().map((t) => t.id).toSet() ?? {};
        for (final r in await _envia?.getStats() ?? <StatsReport>[]) {
          final v = r.values;
          if (r.type != 'media-source' || v['kind'] != 'audio') continue;
          final nivel = ((v['audioLevel'] as num?) ?? 0) * 100;
          texto += '   ${minhas.contains(v['trackIdentifier']) ? 'Voz' : 'Som da tela'}: ${nivel.toStringAsFixed(1)}%';
        }
      } catch (_) {
        // A conexão pode fechar no meio da medição.
      }
    }
    if (mounted) setState(() => _medidas = texto);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      body: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Teste do motor de ligação',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Tudo roda só neste PC. Use fone para se ouvir.'),
            const SizedBox(height: 14),
            Expanded(
                child: Container(
                    width: double.infinity,
                    color: Colors.black,
                    child: _tela == null
                        ? const Center(child: Text('A tela transmitida aparece aqui'))
                        : RTCVideoView(_video))),
            const SizedBox(height: 12),
            Text(_medidas),
            if (_erro.isNotEmpty)
              SelectableText(_erro, style: const TextStyle(color: Color(0xFFFF9DA0))),
            const SizedBox(height: 12),
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilledButton.icon(
                  onPressed: _ocupado ? null : () => _tentar(_ligarMicrofone),
                  icon: const Icon(Icons.mic_none),
                  label: Text(_voz == null ? 'Ligar microfone' : 'Religar microfone')),
              FilledButton.icon(
                  onPressed: _ocupado ? null : () => _tentar(_transmitir),
                  icon: const Icon(Icons.monitor),
                  label: Text(_tela == null ? 'Transmitir tela' : 'Parar transmissão')),
              DropdownButton<String>(
                  value: _mic,
                  hint: const Text('Nenhum microfone'),
                  onChanged: _ocupado
                      ? null
                      : (v) {
                          setState(() => _mic = v);
                          _tentar(() async {
                            await _parearSaida();
                            if (_voz != null) await _ligarMicrofone();
                          });
                        },
                  items: [
                    for (final m in _mics)
                      DropdownMenuItem(value: m.deviceId, child: Text(m.label))
                  ]),
              DropdownButton<String>(
                  value: _saida,
                  hint: const Text('Saída padrão do Windows'),
                  onChanged: _ocupado
                      ? null
                      : (v) => _tentar(() => _usarSaida(v!)),
                  items: [
                    for (final s in _saidas)
                      DropdownMenuItem(value: s.deviceId, child: Text(s.label))
                  ]),
              FilterChip(
                  label: const Text('Tirar ruído'),
                  selected: _semRuido,
                  onSelected: _ocupado
                      ? null
                      : (v) {
                          _semRuido = v;
                          if (_voz != null) {
                            _tentar(_ligarMicrofone);
                          } else {
                            setState(() {});
                          }
                        }),
              FilterChip(
                  label: const Text('Me ouvir'),
                  selected: _meOuvir,
                  onSelected: _ocupado
                      ? null
                      : (v) {
                          setState(() => _meOuvir = v);
                          _tentar(_volumes);
                        }),
            ]),
          ])));
}

class _Escolher extends StatelessWidget {
  const _Escolher(this.fontes, this.fotos);
  final List<DesktopCapturerSource> fontes;
  final ValueNotifier<Map<String, Uint8List>> fotos;
  @override
  Widget build(BuildContext context) => AlertDialog(
      backgroundColor: painel,
      title: const Text('O que você quer transmitir?'),
      content: SizedBox(
          width: 720,
          height: 440,
          child: GridView.extent(
              maxCrossAxisExtent: 230,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              children: [
                for (final f in fontes)
                  InkWell(
                      onTap: () => Navigator.pop(context, f),
                      child: Column(children: [
                        Expanded(
                            child: ValueListenableBuilder(
                                valueListenable: fotos,
                                builder: (_, mapa, __) {
                                  final foto = mapa[f.id] ?? f.thumbnail;
                                  return foto == null || foto.isEmpty
                                      ? const Icon(Icons.monitor, size: 48)
                                      : Image.memory(foto, fit: BoxFit.contain, gaplessPlayback: true);
                                })),
                        const SizedBox(height: 6),
                        Text(f.type == SourceType.Screen ? 'Tela: ${f.name}' : f.name,
                            maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
                      ]))
              ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'))
      ]);
}
