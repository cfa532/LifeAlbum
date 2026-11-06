package uk.inoku.lifedrive.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache

/** Share decoded thumbnails between list rows and message bubbles. */
object ChatAvatarImages {
    private val cache=object:LruCache<String,Bitmap>(8*1024*1024){
        override fun sizeOf(key:String,value:Bitmap)=value.byteCount
    }
    @Volatile private var epoch=0L
    fun cached(bytes:ByteArray):Bitmap?=cache.get(hex(sha(bytes)))
    fun image(bytes:ByteArray):Bitmap? {
        val id=hex(sha(bytes));cache.get(id)?.let{return it}
        val expected=epoch
        val bounds=BitmapFactory.Options().apply{inJustDecodeBounds=true};BitmapFactory.decodeByteArray(bytes,0,bytes.size,bounds)
        if(bounds.outWidth<=0||bounds.outHeight<=0)return null
        var sample=1;while(maxOf(bounds.outWidth,bounds.outHeight)/sample>160)sample*=2
        return BitmapFactory.decodeByteArray(bytes,0,bytes.size,BitmapFactory.Options().apply{inSampleSize=sample})?.also{image->
            synchronized(this){if(expected==epoch)cache.put(id,image)}
        }
    }
    @Synchronized fun clear(){epoch++;cache.evictAll()}
}
