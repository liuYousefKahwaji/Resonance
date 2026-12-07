package com.ryanheise.just_audio;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessingPipeline;
import androidx.media3.common.audio.AudioProcessor;
import com.google.common.collect.ImmutableList;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import org.junit.Test;

public final class ResonanceSoundProcessorTest {
    @Test
    public void emptyPollsAllowStereoPlaybackAfterInitialLoadAndReset() throws Exception {
        AudioProcessingPipeline pipeline = new AudioProcessingPipeline(
                ImmutableList.of(new ResonanceSoundProcessor()));

        assertStereoPlayback(pipeline, 44100);
        pipeline.reset();
        assertStereoPlayback(pipeline, 48000);
    }

    private static void assertStereoPlayback(AudioProcessingPipeline pipeline, int sampleRate)
            throws AudioProcessor.UnhandledAudioFormatException {
        pipeline.configure(new AudioProcessor.AudioFormat(sampleRate, 2, C.ENCODING_PCM_16BIT));
        pipeline.flush();
        assertFalse(pipeline.getOutput().hasRemaining());

        ByteBuffer frame = ByteBuffer.allocateDirect(4).order(ByteOrder.nativeOrder());
        frame.putShort((short) 1200).putShort((short) -2400).flip();
        pipeline.queueInput(frame);
        assertFalse(frame.hasRemaining());
        ByteBuffer output = pipeline.getOutput();
        assertEquals(4, output.remaining());
        assertEquals(1200, output.getShort());
        assertEquals(-2400, output.getShort());
        assertFalse(pipeline.getOutput().hasRemaining());
    }
}
