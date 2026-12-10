import 'playback_preferences.dart';

List<String> playbackEffectFilters(PlaybackAdjustments adjustments, {double? volume}) {
  final effects = adjustments.effects;
  final filters = [
    if (adjustments.equalizer.isActive)
      for (var index = 0; index < equalizerBandFrequencies.length; index++)
        'equalizer=f=${equalizerBandFrequencies[index].toStringAsFixed(0)}:t=q:w=0.70:g=${adjustments.equalizer.gainsDb[index].toStringAsFixed(2)}',
    if (effects.hasAdditionalEffect) _additionalFilter(effects),
    if (effects.hasReverb) _reverbGraph(effects),
    if (effects.hasOrbit) ...[
      'aformat=channel_layouts=stereo',
      'apulsator=mode=sine:amount=${(.82 * effects.orbitIntensity).toStringAsFixed(4)}:'
          'offset_l=0:offset_r=0.5:timing=hz:hz=${(.18 * effects.orbitSpeed).toStringAsFixed(3)}',
    ],
  ];
  if (volume != null && volume != 1) filters.add('volume=${volume.toStringAsFixed(5)}');
  if (effects.isActive || (volume != null && (volume > 1 || adjustments.equalizer.isActive))) {
    filters.add('alimiter=limit=0.98:attack=2:release=35:level=0:latency=1');
  }
  return filters;
}

String _reverbGraph(SoundEffectsSettings effects) {
  final hall = effects.reverb == ReverbMode.hall;
  // Keep the dry path at unity. High-pass the reflections so bass does not
  // pile up, and diffuse them in two stages. End with the dry track's clock.
  final early = hall
      ? 'aecho=in_gain=0:out_gain=1:delays=23|31|43|59|83|107:decays=.63|.55|.48|.38|.31|.26'
      : 'aecho=in_gain=0:out_gain=1:delays=11|17|26|38|54|73:decays=.66|.55|.44|.33|.25|.18';
  final late = hall
      ? 'aecho=in_gain=1:out_gain=1:delays=37|71|113|167|229|313|437:decays=.52|.40|.31|.23|.16|.11|.07'
      : 'aecho=in_gain=1:out_gain=1:delays=19|37|67|101|151:decays=.42|.32|.21|.13|.08';
  return 'asplit[dry][wet];[wet]highpass=f=170,lowpass=f=4600,volume=0.1,$early,$late,'
      'volume=${(effects.reverbIntensity * 10).toStringAsFixed(4)}[reflections];'
      '[dry][reflections]amix=inputs=2:duration=first:normalize=0';
}

String _additionalFilter(SoundEffectsSettings effects) {
  final amount = effects.additionalIntensity;
  final mix = amount.toStringAsFixed(4);
  final delay = effects.echoDelayMs.round();
  return switch (effects.additionalEffect) {
    AdditionalAudioEffect.off => 'anull',
    AdditionalAudioEffect.tape =>
      'lowpass=f=${(13500 - 10000 * amount).round()},'
          'acompressor=threshold=0.24:ratio=${(1 + 2 * amount).toStringAsFixed(3)}:attack=12:release=110',
    AdditionalAudioEffect.vinyl =>
      'highpass=f=${(40 + 160 * amount).round()},lowpass=f=${(15000 - 9500 * amount).round()},'
          "aeval=exprs='val(ch)+if(lt(random(0),0.0015),0.035*$mix*(2*random(1)-1),0)':c=same",
    AdditionalAudioEffect.echo =>
      'asplit[echoDry][echoWet];[echoWet]volume=0.4,'
          'aecho=in_gain=0:out_gain=1:delays=$delay|${delay * 2}|${delay * 3}:decays=0.65|0.30|0.14,'
          'volume=${(1.8 * amount).toStringAsFixed(4)}[echoTail];'
          '[echoDry][echoTail]amix=inputs=2:duration=first:normalize=0',
    AdditionalAudioEffect.chorus =>
      'asplit[chorusDry][chorusWet];[chorusWet]'
          'chorus=0.60:0.70:22|30:0.55|0.4:0.34|0.53:3|4,volume=$mix[chorusTail];'
          '[chorusDry][chorusTail]amix=inputs=2:duration=first:normalize=0',
    AdditionalAudioEffect.radio =>
      'highpass=f=${(140 + 720 * amount).round()},lowpass=f=${(6500 - 3600 * amount).round()}',
    AdditionalAudioEffect.nightListening =>
      'acompressor=threshold=${(0.25 - 0.14 * amount).toStringAsFixed(3)}:'
          'ratio=${(1 + 6 * amount).toStringAsFixed(3)}:attack=12:release=160:makeup=${(1 + amount).toStringAsFixed(3)}',
  };
}
