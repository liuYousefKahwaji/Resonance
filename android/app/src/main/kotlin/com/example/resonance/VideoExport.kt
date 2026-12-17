package com.example.resonance

import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

/** Encode the static scene and time-indexed lyric layers without screen capture. */
object VideoExport {
    private val busy = AtomicBoolean()
    @Volatile private var cancelled = false
    fun register(engine: FlutterEngine) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "resonance/video_export")
        val main = Handler(Looper.getMainLooper())
        channel.setMethodCallHandler { call, result ->
            if (call.method == "cancel") {
                cancelled = true
                result.success(null)
            } else if (call.method != "encode") {
                result.notImplemented()
            } else if (!busy.compareAndSet(false, true)) {
                result.error("BUSY", "Export already running", null)
            } else {
                cancelled = false
                Thread {
                    try {
                        encode(File(call.argument<String>("folder")!!),call.argument<String>("out")!!,
                            call.argument<Int>("width")!!,call.argument<Int>("height")!!,
                            call.argument<List<Int>>("keys")!!,call.argument<Int>("frames")!!,
                            call.argument<Int>("fps") ?: 30,call.argument<Int>("bitrate") ?: 3000000) { fraction ->
                            main.post { channel.invokeMethod("progress",fraction) }
                        }
                        main.post { result.success(null) }
                    } catch (ex: Exception) {
                        main.post { result.error("ENCODE",ex.message,null) }
                    } finally { busy.set(false) }
                }.start()
            }
        }
    }

    private fun encode(dir: File, output: String, w: Int, h: Int, keys: List<Int>, frames: Int,
                       fps: Int, bitrate: Int, progress: (Double)->Unit) {
        require(fps in 24..30 && bitrate in 1000000..5500000 && w > 0 && h > 0 && w % 2 == 0 && h % 2 == 0)
        val codec = MediaCodec.createEncoderByType("video/avc")
        val audio = MediaExtractor()
        val mux = MediaMuxer(output,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            audio.setDataSource(File(dir,"sound.m4a").path)
            val ai = (0 until audio.trackCount).first { audio.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/")==true }
            audio.selectTrack(ai)
            val aTrack = mux.addTrack(audio.getTrackFormat(ai))
            val format = MediaFormat.createVideoFormat("video/avc",w,h).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT,MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
                setInteger(MediaFormat.KEY_BIT_RATE,bitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE,fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL,2)
            }
            codec.configure(format,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            val base = requireNotNull(BitmapFactory.decodeFile(File(dir,"base.png").path))
            val layer = base.copy(android.graphics.Bitmap.Config.ARGB_8888,true)
            val canvas = Canvas(layer)
            val pixels = IntArray(w*h)
            val planes = arrayOf(ByteArray(w*h),ByteArray(w*h/4),ByteArray(w*h/4))
            val info = MediaCodec.BufferInfo()
            val packet = ByteBuffer.allocateDirect(256*1024)
            val sample = MediaCodec.BufferInfo()
            var index = 0
            var frame = 0
            var vTrack = -1
            var written = 0
            var deadline = android.os.SystemClock.elapsedRealtime()+30000
            // AAC priming packets may have negative timestamps. Only -1 denotes EOF.
            while (audio.sampleTime < 0 && audio.sampleTrackIndex >= 0) {
                if (!audio.advance()) break
            }
            var audioPackets = 0
            fun writeAudio(until: Long) {
                while(audio.sampleTime >= 0 && audio.sampleTime <= until) {
                    packet.clear()
                    val count = audio.readSampleData(packet,0)
                    if(count < 0) break
                    sample.set(0,count,audio.sampleTime,0)
                    mux.writeSampleData(aTrack,packet,sample)
                    audioPackets++
                    audio.advance()
                }
            }
            while(true) {
                check(!cancelled && android.os.SystemClock.elapsedRealtime()<deadline) { "Video export cancelled or timed out" }
                val slot = if(frame<=frames) codec.dequeueInputBuffer(5000) else -1
                if(slot>=0) {
                    val time = frame*1000000L/fps
                    if(frame==frames) {
                        codec.queueInputBuffer(slot,0,0,time,MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    } else {
                        if(index<keys.size && keys[index]==frame) {
                            val frameFile = File(dir, "frame-$index.png")
                            val waitUntil = android.os.SystemClock.elapsedRealtime() + 30000
                            while (!frameFile.exists()) {
                                check(!cancelled && android.os.SystemClock.elapsedRealtime() < waitUntil) {
                                    "Timed out waiting for a video frame"
                                }
                                Thread.sleep(8)
                            }
                            val overlay = requireNotNull(BitmapFactory.decodeFile(frameFile.path))
                            frameFile.delete()
                            canvas.drawBitmap(base,0f,0f,null)
                            canvas.drawBitmap(overlay,0f,0f,null)
                            overlay.recycle()
                            layer.getPixels(pixels,0,w,0,0,w,h)
                            toYuv(pixels,w,h,planes)
                            index++
                        }
                        val image = requireNotNull(codec.getInputImage(slot))
                        for(i in 0..2) {
                            val plane = image.planes[i]
                            val width = if(i==0) w else w/2
                            val height = if(i==0) h else h/2
                            val buffer = plane.buffer
                            val step = plane.pixelStride
                            for(row in 0 until height) {
                                val offset = row*plane.rowStride
                                val src = row*width
                                if(step==1) {
                                    buffer.position(offset)
                                    buffer.put(planes[i],src,width)
                                } else {
                                    for(col in 0 until width) buffer.put(offset+col*step,planes[i][src+col])
                                }
                            }
                        }
                        codec.queueInputBuffer(slot,0,w*h*3/2,time,0)
                    }
                    if(frame%15==0)progress(frame.toDouble()/frames)
                    frame++
                }
                val out = codec.dequeueOutputBuffer(info,if(slot<0)10000L else 0L)
                if(out==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    vTrack=mux.addTrack(codec.outputFormat)
                    mux.start()
                } else if(out>=0) {
                    if(info.size>0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG==0) {
                        writeAudio(info.presentationTimeUs)
                        mux.writeSampleData(vTrack,requireNotNull(codec.getOutputBuffer(out)),info)
                        written++
                        deadline=android.os.SystemClock.elapsedRealtime()+30000
                    }
                    codec.releaseOutputBuffer(out,false)
                    if(info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0)break
                }
            }
            check(written>0)
            writeAudio(Long.MAX_VALUE)
            check(audioPackets>0) { "Missing AAC samples" }
            mux.stop()
            base.recycle()
            layer.recycle()
        } finally {
            runCatching { codec.stop() }
            codec.release()
            audio.release()
            mux.release()
        }
    }

    private fun toYuv(pixels: IntArray,w: Int,h: Int,dst: Array<ByteArray>) {
        var uv=0
        for(y in 0 until h) for(x in 0 until w) {
            val i=y*w+x
            val pixel=pixels[i]
            val r=pixel shr 16 and 255
            val g=pixel shr 8 and 255
            val b=pixel and 255
            dst[0][i]=(((66*r+129*g+25*b+128) shr 8)+16).toByte()
            if(y%2==0 && x%2==0) {
                dst[1][uv]=(((-38*r-74*g+112*b+128) shr 8)+128).toByte()
                dst[2][uv++]=(((112*r-94*g-18*b+128) shr 8)+128).toByte()
            }
        }
    }
}
