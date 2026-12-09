package com.mhasanzare82.audioplayerv2

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView

class NotificationVolumeActivity : Activity() {
    companion object {
        const val ACTION_VOLUME_CHANGED = "com.mhasanzare82.audioplayer.NOTIFICATION_VOLUME_CHANGED"
        const val EXTRA_VOLUME_PERCENT = "volume_percent"
        private const val PREFS_NAME = "main_player_notification"
        private const val PREF_VOLUME = "volume_percent"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setTitle("تنظیم صدای پلیر")
        setFinishOnTouchOutside(true)

        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(20), dp(24), dp(12))
        }
        val valueLabel = TextView(this).apply {
            textSize = 18f
            gravity = Gravity.CENTER
        }
        val seekBar = SeekBar(this).apply { max = 100 }
        val closeButton = Button(this).apply {
            text = "بستن"
            setOnClickListener { finish() }
        }
        val initial = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getInt(PREF_VOLUME, 100).coerceIn(0, 100)
        valueLabel.text = "$initial٪"
        seekBar.progress = initial
        seekBar.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar?, progress: Int, fromUser: Boolean) {
                valueLabel.text = "$progress٪"
                if (fromUser) {
                    getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit()
                        .putInt(PREF_VOLUME, progress).apply()
                    sendBroadcast(Intent(ACTION_VOLUME_CHANGED).setPackage(packageName)
                        .putExtra(EXTRA_VOLUME_PERCENT, progress))
                }
            }
            override fun onStartTrackingTouch(bar: SeekBar?) = Unit
            override fun onStopTrackingTouch(bar: SeekBar?) = Unit
        })
        container.addView(valueLabel, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
        ))
        container.addView(seekBar, LinearLayout.LayoutParams(
            dp(280), ViewGroup.LayoutParams.WRAP_CONTENT
        ))
        container.addView(closeButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
        ))
        setContentView(container)
        window?.setLayout(dp(340), ViewGroup.LayoutParams.WRAP_CONTENT)
    }
}
