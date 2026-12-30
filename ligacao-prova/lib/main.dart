// Prova do motor de ligação do Conectela: microfone, tela e som, sem navegador e sem rede externa.
// Uma conexão envia e a outra recebe, dentro do próprio programa.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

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
  RTCPeerConnection? _envia, _recebe;
  MediaStream? _voz, _tela;
  MediaStreamTrack? _vozRecebida;
  bool _semRuido = true, _meOuvir = false, _ocupado = false;
  String _erro = '', _medidas = '';
  Timer? _relogio;

  @override
  void initState() {
    super.initState();
    _video.initialize();
    _relogio = Timer.periodic(const Duration(seconds: 1), (_) => _medir());
  }

  @override
  void dispose() {
    _relogio?.cancel();
    _desligar();
    _video.dispose();
    super.dispose();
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
    await _envia?.close();
    await _recebe?.close();
    _envia = _recebe = null;
  }

  Future<void> _desligar() async {
    await _fecharConexao();
    await _soltar(_voz);
    await _soltar(_tela);
    _voz = _tela = null;
  }

  Future<void> _conectar() async {
    await _fecharConexao();
    final a = await createPeerConnection({}), b = await createPeerConnection({});
    _envia = a;
    _recebe = b;
    final paraA = <RTCIceCandidate>[], paraB = <RTCIceCandidate>[];
    var pronto = false;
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
    for (final s in [_voz, _tela]) {
      for (final t in s?.getTracks() ?? <MediaStreamTrack>[]) {
        await a.addTrack(t, s!);
      }
    }
    await a.setLocalDescription(await a.createOffer());
    await b.setRemoteDescription((await a.getLocalDescription())!);
    await b.setLocalDescription(await b.createAnswer());
    await a.setRemoteDescription((await b.getLocalDescription())!);
    pronto = true;
    for (final c in paraA) {
      await a.addCandidate(c);
    }
    for (final c in paraB) {
      await b.addCandidate(c);
    }
  }

  // O som da tela fica mudo aqui porque ele já sai na caixa deste mesmo PC.
  Future<void> _volumes() async {
    final voz = _vozRecebida;
    if (voz != null) await Helper.setVolume(_meOuvir ? 1 : 0, voz);
    for (final t in _video.srcObject?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      await Helper.setVolume(0, t);
    }
  }

  Future<void> _ligarMicrofone() async {
    await _soltar(_voz);
    _voz = null;
    _voz = await navigator.mediaDevices.getUserMedia({
      'audio': {
        'noiseSuppression': _semRuido,
        'echoCancellation': true,
        'autoGainControl': true
      },
      'video': false
    });
    await _conectar();
  }

  Future<void> _transmitir() async {
    if (_tela != null) {
      await _soltar(_tela);
      _tela = null;
      return _conectar();
    }
    final fontes = await desktopCapturer.getSources(
        types: [SourceType.Screen, SourceType.Window],
        thumbnailSize: ThumbnailSize(320, 180));
    if (!mounted) return;
    final fonte = await showDialog<DesktopCapturerSource>(
        context: context, builder: (_) => _Escolher(fontes));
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
          if (r.type != 'inbound-rtp') continue;
          final v = r.values;
          if (v['kind'] == 'video') {
            texto += '   Tela: ${v['frameWidth']}x${v['frameHeight']}, ${v['framesPerSecond'] ?? 0} quadros';
          } else {
            final nivel = ((v['audioLevel'] as num?) ?? 0) * 100;
            final voz = v['trackIdentifier'] == _vozRecebida?.id;
            texto += '   ${voz ? 'Voz' : 'Som da tela'}: ${nivel.toStringAsFixed(1)}%';
          }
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
                  onSelected: (v) {
                    setState(() => _meOuvir = v);
                    _volumes();
                  }),
            ]),
          ])));
}

class _Escolher extends StatelessWidget {
  const _Escolher(this.fontes);
  final List<DesktopCapturerSource> fontes;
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
                            child: f.thumbnail == null || f.thumbnail!.isEmpty
                                ? const Icon(Icons.monitor, size: 48)
                                : Image.memory(f.thumbnail!, fit: BoxFit.contain)),
                        const SizedBox(height: 6),
                        Text(f.type == SourceType.Screen ? 'Tela: ${f.name}' : f.name,
                            maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
                      ]))
              ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'))
      ]);
}
