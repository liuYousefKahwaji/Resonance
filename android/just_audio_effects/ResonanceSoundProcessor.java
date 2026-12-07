package com.ryanheise.just_audio;

import android.content.Context;
import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

/** Sample processing lives with the player, so it also applies to remote sources. */
final class ResonanceSoundProcessor extends BaseAudioProcessor {
    private enum ReverbMode { OFF, ROOM, HALL }

    private static final class Settings {
        final ReverbMode reverb;
        final float reverbAmount;
        final float orbitAmount;
        final double orbitSpeed;

        Settings(ReverbMode reverb, float reverbAmount, float orbitAmount, double orbitSpeed) {
            this.reverb = reverb;
            this.reverbAmount = reverbAmount;
            this.orbitAmount = orbitAmount;
            this.orbitSpeed = orbitSpeed;
        }
    }

    private volatile Settings requested = new Settings(ReverbMode.OFF, 0, 0, 1);
    private ReverbMode activeReverb = ReverbMode.OFF;
    private float reverbAmount;
    private float orbitAmount;
    private float rampStep;
    private double orbitPhase;
    private double baseOrbitStep;
    private Reverb leftReverb;
    private Reverb rightReverb;

    static DefaultRenderersFactory renderers(Context context, ResonanceSoundProcessor effect) {
        return new DefaultRenderersFactory(context) {
            @Override
            protected AudioSink buildAudioSink(Context context, boolean floatOutput, boolean trackPlaybackParams) {
                return new DefaultAudioSink.Builder(context)
                        // Media3's float-output path bypasses custom processors in 1.4.1.
                        .setEnableFloatOutput(false)
                        .setEnableAudioTrackPlaybackParams(trackPlaybackParams)
                        .setAudioProcessors(new AudioProcessor[] { effect })
                        .build();
            }
        };
    }

    boolean select(String name, double reverbIntensity, boolean orbitEnabled,
            double orbitIntensity, double orbitSpeed) {
        if (name == null || !Double.isFinite(reverbIntensity)
                || !Double.isFinite(orbitIntensity) || !Double.isFinite(orbitSpeed)) return false;
        ReverbMode reverb;
        switch (name) {
            case "off": reverb = ReverbMode.OFF; break;
            case "room": reverb = ReverbMode.ROOM; break;
            case "hall": reverb = ReverbMode.HALL; break;
            default: return false;
        }
        float wet = reverb == ReverbMode.OFF ? 0 : (float) Math.max(0, Math.min(1, reverbIntensity));
        float orbit = orbitEnabled ? (float) Math.max(0, Math.min(1, orbitIntensity)) : 0;
        requested = new Settings(wet == 0 ? ReverbMode.OFF : reverb, wet, orbit,
                Math.max(0.5, Math.min(2.5, orbitSpeed)));
        return true;
    }

    boolean isRequested() {
        Settings settings = requested;
        return settings.reverb != ReverbMode.OFF || settings.orbitAmount > 0;
    }

    @Override
    protected AudioFormat onConfigure(AudioFormat input) {
        // Keep unsupported and multichannel material on its original route.
        if (input.encoding != C.ENCODING_PCM_16BIT || input.channelCount < 1 || input.channelCount > 2) {
            return AudioFormat.NOT_SET;
        }
        // Stereo output lets mono songs orbit too. At zero effect both channels
        // carry exactly the original samples, with no filtering or clipping.
        return new AudioFormat(input.sampleRate, 2, input.encoding);
    }

    @Override
    protected void onFlush() {
        if (outputAudioFormat == AudioFormat.NOT_SET) return;
        int sampleRate = outputAudioFormat.sampleRate;
        rampStep = 1.0f / (sampleRate * 0.025f);
        baseOrbitStep = 2 * Math.PI * 0.18 / sampleRate;
        if (leftReverb == null || leftReverb.sampleRate != sampleRate) {
            leftReverb = new Reverb(sampleRate, new int[] { 23, 31, 39, 47 }, 5);
            rightReverb = new Reverb(sampleRate, new int[] { 26, 34, 43, 51 }, 7);
        }
        activeReverb = requested.reverb;
        reverbAmount = 0;
        orbitAmount = 0;
        orbitPhase = 0;
        leftReverb.clear();
        rightReverb.clear();
    }

    @Override
    protected void onReset() {
        leftReverb = null;
        rightReverb = null;
        activeReverb = ReverbMode.OFF;
        reverbAmount = 0;
        orbitAmount = 0;
    }

    private float ramp(float amount, float goal) {
        if (amount < goal) return Math.min(goal, amount + rampStep);
        return Math.max(goal, amount - rampStep);
    }

    @Override
    public void queueInput(ByteBuffer input) {
        // Media3 polls with its shared empty buffer before decoding and after a
        // flush. Our unallocated output buffer can be that same object.
        if (!input.hasRemaining()) return;
        int samples = input.remaining() / inputAudioFormat.bytesPerFrame;
        ByteBuffer output = replaceOutputBuffer(samples * outputAudioFormat.bytesPerFrame);
        Settings target = requested;
        boolean stereo = inputAudioFormat.channelCount == 2;
        if (stereo && target.reverb == ReverbMode.OFF && target.orbitAmount == 0
                && reverbAmount == 0 && orbitAmount == 0) {
            output.put(input);
            output.flip();
            return;
        }
        input.order(ByteOrder.nativeOrder());
        double orbitStep = baseOrbitStep * target.orbitSpeed;
        for (int sample = 0; sample < samples; sample++) {
            short originalLeft = input.getShort();
            short originalRight = stereo ? input.getShort() : originalLeft;

            if (activeReverb != target.reverb && reverbAmount == 0) {
                activeReverb = target.reverb;
                leftReverb.clear();
                rightReverb.clear();
            }
            reverbAmount = ramp(reverbAmount, activeReverb == target.reverb ? target.reverbAmount : 0);
            orbitAmount = ramp(orbitAmount, target.orbitAmount);
            if (reverbAmount == 0 && orbitAmount == 0) {
                output.putShort(originalLeft);
                output.putShort(originalRight);
                continue;
            }

            float left = originalLeft / 32768f;
            float right = originalRight / 32768f;
            if (reverbAmount > 0) {
                boolean hall = activeReverb == ReverbMode.HALL;
                float feedback = hall ? 0.87f : 0.59f;
                float wet = reverbAmount * (hall ? 0.88f : 0.74f);
                float echoLeft = leftReverb.process(0.8f * left + 0.2f * right, feedback);
                float echoRight = rightReverb.process(0.8f * right + 0.2f * left, feedback);
                left += wet * echoLeft;
                right += wet * echoRight;
            }
            if (orbitAmount > 0) {
                float pan = (float) Math.sin(orbitPhase) * 0.93f * orbitAmount;
                orbitPhase += orbitStep;
                if (orbitPhase >= 2 * Math.PI) orbitPhase -= 2 * Math.PI;
                float crossfeed = 0.13f * orbitAmount;
                float crossedLeft = left + (right - left) * crossfeed;
                float crossedRight = right + (left - right) * crossfeed;
                left = crossedLeft * (float) Math.sqrt(1 - pan);
                right = crossedRight * (float) Math.sqrt(1 + pan);
            }
            // One gain for both channels keeps the position of a loud sound intact.
            float peak = Math.max(Math.abs(left), Math.abs(right));
            float headroom = peak > 0.999f ? 0.999f / peak : 1;
            output.putShort((short) Math.round(left * headroom * 32768));
            output.putShort((short) Math.round(right * headroom * 32768));
        }
        output.flip();
    }

    /** Parallel damped combs with a diffuser create a stereo room response. */
    private static final class Reverb {
        final int sampleRate;
        final float[][] lines;
        final float[] damped;
        final int[] positions;
        final float[] diffuser;
        final float lowCutAlpha;
        float lowCutState;
        int diffusionPosition;

        Reverb(int sampleRate, int[] delays, int diffusionDelay) {
            this.sampleRate = sampleRate;
            lowCutAlpha = (float) (1 - Math.exp(-2 * Math.PI * 170 / sampleRate));
            lines = new float[delays.length][];
            damped = new float[delays.length];
            positions = new int[delays.length];
            for (int i = 0; i < delays.length; i++) {
                lines[i] = new float[Math.max(1, sampleRate * delays[i] / 1000)];
            }
            diffuser = new float[Math.max(1, sampleRate * diffusionDelay / 1000)];
        }

        void clear() {
            for (float[] line : lines) Arrays.fill(line, 0);
            Arrays.fill(damped, 0);
            Arrays.fill(positions, 0);
            Arrays.fill(diffuser, 0);
            lowCutState = 0;
            diffusionPosition = 0;
        }

        float process(float input, float feedback) {
            // Only reflections are filtered. Keep transients and bass on the dry path.
            lowCutState += lowCutAlpha * (input - lowCutState);
            float filtered = input - lowCutState;
            float sum = 0;
            for (int i = 0; i < lines.length; i++) {
                float[] line = lines[i];
                int index = positions[i];
                float delayed = line[index];
                damped[i] = 0.62f * delayed + 0.38f * damped[i];
                line[index] = 0.72f * filtered + feedback * damped[i];
                positions[i] = index + 1 < line.length ? index + 1 : 0;
                sum += delayed;
            }
            float reflections = 0.48f * sum;
            float delayed = diffuser[diffusionPosition];
            diffuser[diffusionPosition] = reflections + 0.52f * delayed;
            diffusionPosition = diffusionPosition + 1 < diffuser.length ? diffusionPosition + 1 : 0;
            return delayed - 0.52f * reflections;
        }
    }
}
