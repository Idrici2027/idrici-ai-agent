import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'idrisi_spec.dart';

/// إعدادات المحوّل (تُقرأ من رأس ملف .idrisi). بنية M11:
/// ترميز موضعي دوّار (RoPE) بدل جدول مواضع مكتسب، وشبكة أمامية مبوّبة SwiGLU.
class IdrisiConfig {
  const IdrisiConfig({
    required this.vocab,
    required this.dModel,
    required this.nLayers,
    required this.nHeads,
    required this.dFf,
    required this.maxSeq,
  });

  final int vocab, dModel, nLayers, nHeads, dFf, maxSeq;

  factory IdrisiConfig.fromJson(Map<String, Object?> j) {
    int n(String k) {
      final v = j[k];
      if (v is! int || v < 1) throw FormatException('إعداد غير صالح: $k');
      return v;
    }

    final c = IdrisiConfig(
      vocab: n('vocab'),
      dModel: n('d_model'),
      nLayers: n('n_layers'),
      nHeads: n('n_heads'),
      dFf: n('d_ff'),
      maxSeq: n('max_seq'),
    );
    if (c.dModel % c.nHeads != 0) {
      throw const FormatException('d_model يجب أن يقبل القسمة على n_heads.');
    }
    if (c.vocab > 200000 || c.dModel > 1024 || c.nLayers > 24 || c.maxSeq > 4096) {
      throw const FormatException('حجم النموذج يتجاوز الحد المسموح على الهاتف.');
    }
    return c;
  }
}

/// ملف أوزان IDLM بعد قراءته والتحقق من سلامته (انظر export.py).
class IdrisiModelFile {
  IdrisiModelFile._(this.config, this.tensors, this.meta, this.vocabSha256);

  final IdrisiConfig config;
  final Map<String, Float32List> tensors;
  final Map<String, Object?> meta;
  final String vocabSha256;

  static IdrisiModelFile parse(Uint8List bytes) {
    if (bytes.length < 12 ||
        bytes[0] != 0x49 || bytes[1] != 0x44 || bytes[2] != 0x4C || bytes[3] != 0x4D) {
      throw const FormatException('الملف ليس نموذج إدريسي (IDLM).');
    }
    final bd = ByteData.sublistView(bytes);
    final version = bd.getUint32(4, Endian.little);
    if (version != IdrisiSpec.formatVersion) {
      throw FormatException('إصدار صيغة غير مدعوم: $version');
    }
    final headerLen = bd.getUint32(8, Endian.little);
    final dataStart = 12 + headerLen;
    if (headerLen == 0 || dataStart > bytes.length) {
      throw const FormatException('رأس النموذج تالف.');
    }
    final header = jsonDecode(utf8.decode(bytes.sublist(12, dataStart)));
    if (header is! Map) throw const FormatException('رأس النموذج غير صالح.');
    final digest = sha256.convert(Uint8List.sublistView(bytes, dataStart)).toString();
    if (digest != header['data_sha256']) {
      throw const FormatException('فشل فحص سلامة أوزان النموذج.');
    }
    final config = IdrisiConfig.fromJson(Map<String, Object?>.from(header['config'] as Map));
    final tensors = <String, Float32List>{};
    for (final raw in (header['tensors'] as List)) {
      final t = raw as Map;
      final count = t['count'] as int;
      final offset = t['offset'] as int;
      if (offset < 0 || count < 0 || dataStart + offset + count * 4 > bytes.length) {
        throw const FormatException('جدول الأوزان خارج حدود الملف.');
      }
      final out = Float32List(count);
      final base = dataStart + offset;
      for (var i = 0; i < count; i++) {
        out[i] = bd.getFloat32(base + i * 4, Endian.little);
      }
      tensors[t['name'] as String] = out;
    }
    final meta = header['meta'];
    return IdrisiModelFile._(config, tensors,
        meta is Map ? Map<String, Object?>.from(meta) : <String, Object?>{},
        (header['vocab_sha256'] ?? '') as String);
  }

  static String vocabDigest(String vocabJson) =>
      sha256.convert(utf8.encode(vocabJson)).toString();
}

class _Layer {
  _Layer(this.ln1g, this.ln1b, this.wq, this.wk, this.wv, this.wo,
      this.ln2g, this.ln2b, this.w1, this.w2);
  final Float32List ln1g, ln1b, wq, wk, wv, wo, ln2g, ln2b, w1, w2;
}

/// المحوّل المستقل لإدريسي (M11): استدلال فقط (التدريب يتم خارج الهاتف، انظر tools/idrisi_lm).
/// الترقية: RoPE (ترميز موضعي دوّار) + SwiGLU (شبكة أمامية مبوّبة) بدل ReLU.
class IdrisiLm {
  IdrisiLm._(this.config, this._e, this._layers, this._lnfg, this._lnfb, this.meta);

  final IdrisiConfig config;
  final Map<String, Object?> meta;
  final Float32List _e, _lnfg, _lnfb;
  final List<_Layer> _layers;

  factory IdrisiLm.fromFile(IdrisiModelFile f) {
    final c = f.config;
    Float32List t(String name, int expected) {
      final v = f.tensors[name];
      if (v == null || v.length != expected) {
        throw FormatException('الوزن مفقود أو بحجم خاطئ: $name');
      }
      return v;
    }

    final d = c.dModel;
    final layers = <_Layer>[
      for (var l = 0; l < c.nLayers; l++)
        _Layer(
          t('l$l.ln1_g', d), t('l$l.ln1_b', d),
          t('l$l.Wq', d * d), t('l$l.Wk', d * d), t('l$l.Wv', d * d), t('l$l.Wo', d * d),
          t('l$l.ln2_g', d), t('l$l.ln2_b', d),
          t('l$l.W1', d * 2 * c.dFf), t('l$l.W2', c.dFf * d),
        ),
    ];
    return IdrisiLm._(c, t('E', c.vocab * d), layers,
        t('lnf_g', d), t('lnf_b', d), f.meta);
  }

  IdrisiSession newSession() => IdrisiSession._(this);
}

/// جلسة توليد واحدة بذاكرة مفاتيح/قيم (KV cache). غير آمنة للاستخدام المتوازي.
class IdrisiSession {
  IdrisiSession._(this.model)
      : _k = [
          for (var l = 0; l < model.config.nLayers; l++)
            Float32List(model.config.maxSeq * model.config.dModel)
        ],
        _v = [
          for (var l = 0; l < model.config.nLayers; l++)
            Float32List(model.config.maxSeq * model.config.dModel)
        ],
        _x = Float32List(model.config.dModel),
        _h = Float32List(model.config.dModel),
        _q = Float32List(model.config.dModel),
        _ctx = Float32List(model.config.dModel),
        _tmp = Float32List(model.config.dModel),
        _ff = Float32List(2 * model.config.dFf),
        _scores = Float32List(model.config.maxSeq) {
    final c = model.config;
    final dh = c.dModel ~/ c.nHeads;
    final half = dh ~/ 2;
    _cos = Float32List(c.maxSeq * half);
    _sin = Float32List(c.maxSeq * half);
    final base = 10000.0;
    for (var pos = 0; pos < c.maxSeq; pos++) {
      for (var i = 0; i < half; i++) {
        final invFreq = 1.0 / math.pow(base, (2 * i) / dh).toDouble();
        final ang = pos * invFreq;
        _cos[pos * half + i] = math.cos(ang);
        _sin[pos * half + i] = math.sin(ang);
      }
    }
  }

  final IdrisiLm model;
  final List<Float32List> _k, _v;
  final Float32List _x, _h, _q, _ctx, _tmp, _ff, _scores;
  late final Float32List _cos, _sin;
  int length = 0;

  static const double _eps = 1e-5;

  void _layerNorm(Float32List x, Float32List g, Float32List b, Float32List out) {
    final n = x.length;
    var mean = 0.0;
    for (var i = 0; i < n; i++) {
      mean += x[i];
    }
    mean /= n;
    var variance = 0.0;
    for (var i = 0; i < n; i++) {
      final dv = x[i] - mean;
      variance += dv * dv;
    }
    variance /= n;
    final inv = 1.0 / math.sqrt(variance + _eps);
    for (var i = 0; i < n; i++) {
      out[i] = (x[i] - mean) * inv * g[i] + b[i];
    }
  }

  /// out = x · W  حيث W بشكل [inN, outN] صف رئيسي.
  void _vecMat(Float32List x, Float32List w, int inN, int outN, Float32List out) {
    for (var j = 0; j < outN; j++) {
      out[j] = 0;
    }
    for (var i = 0; i < inN; i++) {
      final xi = x[i];
      final base = i * outN;
      for (var j = 0; j < outN; j++) {
        out[j] += xi * w[base + j];
      }
    }
  }

  /// تطبيق RoPE على متجه q أو k لرأس واحد (dh بعداً) عند موضع pos.
  void _applyRope(Float32List vec, int off, int dh, int pos) {
    final half = dh ~/ 2;
    final cb = pos * half;
    for (var i = 0; i < half; i++) {
      final x1 = vec[off + 2 * i];
      final x2 = vec[off + 2 * i + 1];
      final c = _cos[cb + i];
      final s = _sin[cb + i];
      vec[off + 2 * i] = x1 * c - x2 * s;
      vec[off + 2 * i + 1] = x1 * s + x2 * c;
    }
  }

  /// يستهلك رمزاً واحداً ويُرجع logits الرمز التالي (أو null إن [wantLogits]=false).
  Float32List? step(int token, {bool wantLogits = true}) {
    final c = model.config;
    if (length >= c.maxSeq) {
      throw StateError('تجاوز السياق الأقصى (${c.maxSeq}).');
    }
    if (token < 0 || token >= c.vocab) throw RangeError.index(token, model._e, 'token');
    final d = c.dModel;
    final pos = length;
    for (var i = 0; i < d; i++) {
      _x[i] = model._e[token * d + i];
    }
    final heads = c.nHeads;
    final dh = d ~/ heads;
    final scale = 1.0 / math.sqrt(dh.toDouble());
    for (var l = 0; l < c.nLayers; l++) {
      final ly = model._layers[l];
      _layerNorm(_x, ly.ln1g, ly.ln1b, _h);
      _vecMat(_h, ly.wq, d, d, _q);
      _vecMat(_h, ly.wk, d, d, _tmp);
      for (var hd = 0; hd < heads; hd++) {
        _applyRope(_q, hd * dh, dh, pos);
        _applyRope(_tmp, hd * dh, dh, pos);
      }
      final kc = _k[l], vc = _v[l];
      for (var i = 0; i < d; i++) {
        kc[pos * d + i] = _tmp[i];
      }
      _vecMat(_h, ly.wv, d, d, _tmp);
      for (var i = 0; i < d; i++) {
        vc[pos * d + i] = _tmp[i];
      }
      for (var hd = 0; hd < heads; hd++) {
        final off = hd * dh;
        var maxScore = -1e30;
        for (var t = 0; t <= pos; t++) {
          var s = 0.0;
          final kb = t * d + off;
          for (var i = 0; i < dh; i++) {
            s += _q[off + i] * kc[kb + i];
          }
          s *= scale;
          _scores[t] = s;
          if (s > maxScore) maxScore = s;
        }
        var sum = 0.0;
        for (var t = 0; t <= pos; t++) {
          final e = math.exp(_scores[t] - maxScore);
          _scores[t] = e;
          sum += e;
        }
        for (var i = 0; i < dh; i++) {
          _ctx[off + i] = 0;
        }
        for (var t = 0; t <= pos; t++) {
          final p = _scores[t] / sum;
          final vb = t * d + off;
          for (var i = 0; i < dh; i++) {
            _ctx[off + i] += p * vc[vb + i];
          }
        }
      }
      _vecMat(_ctx, ly.wo, d, d, _tmp);
      for (var i = 0; i < d; i++) {
        _x[i] += _tmp[i];
      }
      _layerNorm(_x, ly.ln2g, ly.ln2b, _h);
      // SwiGLU: W1 (d × 2F) → [بوابة | رفع]؛ act = silu(بوابة) * رفع.
      _vecMat(_h, ly.w1, d, 2 * c.dFf, _ff);
      for (var i = 0; i < c.dFf; i++) {
        final gate = _ff[i];
        final up = _ff[c.dFf + i];
        final sig = 1.0 / (1.0 + math.exp(-gate));
        _ff[i] = sig * up;
      }
      _vecMat(_ff, ly.w2, c.dFf, d, _tmp);
      for (var i = 0; i < d; i++) {
        _x[i] += _tmp[i];
      }
    }
    length++;
    if (!wantLogits) return null;
    _layerNorm(_x, model._lnfg, model._lnfb, _h);
    final logits = Float32List(c.vocab);
    for (var v = 0; v < c.vocab; v++) {
      var s = 0.0;
      final eb = v * d;
      for (var i = 0; i < d; i++) {
        s += _h[i] * model._e[eb + i];
      }
      logits[v] = s;
    }
    return logits;
  }

  /// يمرر المدخل كاملاً ويُرجع logits الرمز التالي بعد آخر رمز.
  Float32List feed(List<int> tokens) {
    if (tokens.isEmpty) throw ArgumentError('المدخل فارغ.');
    Float32List? last;
    for (var i = 0; i < tokens.length; i++) {
      last = step(tokens[i], wantLogits: i == tokens.length - 1);
    }
    return last!;
  }
}

/// فك الشفرة الجشع مع عقوبة التكرار؛ يطابق generate.py تماماً.
class IdrisiDecoder {
  const IdrisiDecoder({this.maxNewTokens = 64, this.repetitionPenalty = 1.0});
  final int maxNewTokens;
  final double repetitionPenalty;

  List<int> generate(IdrisiLm model, List<int> prompt) {
    if (prompt.isEmpty) throw ArgumentError('المدخل فارغ.');
    if (prompt.length >= model.config.maxSeq) {
      throw ArgumentError('المدخل أطول من السياق الأقصى.');
    }
    final session = model.newSession();
    var logits = session.feed(prompt);
    final out = <int>[];
    final seen = <int>{};
    for (var n = 0; n < maxNewTokens; n++) {
      final eos = logits[IdrisiSpec.eos];
      for (var i = 0; i < IdrisiSpec.numSpecials; i++) {
        logits[i] = -1e9;
      }
      logits[IdrisiSpec.eos] = eos;
      if (repetitionPenalty != 1.0) {
        for (final t in seen) {
          logits[t] = logits[t] > 0 ? logits[t] / repetitionPenalty : logits[t] * repetitionPenalty;
        }
      }
      var best = IdrisiSpec.eos;
      var bestV = logits[best];
      for (var i = IdrisiSpec.numSpecials; i < logits.length; i++) {
        if (logits[i] > bestV) {
          bestV = logits[i];
          best = i;
        }
      }
      if (best == IdrisiSpec.eos) break;
      out.add(best);
      seen.add(best);
      if (session.length >= model.config.maxSeq) break;
      logits = session.step(best)!;
    }
    return out;
  }
}
