package io.github.r0madeus.neomodern

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.DecoratedBarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory

/**
 * Modern portrait QR scanner with Neomodern's dark Editorial styling.
 * Replaces zxing's landscape Holo CaptureActivity.
 */
class QrScanActivity : Activity() {
    private lateinit var barcodeView: DecoratedBarcodeView
    private var handled = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.parseColor("#101012")
        window.navigationBarColor = Color.parseColor("#101012")

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#101012"))
        }

        barcodeView = DecoratedBarcodeView(this).apply {
            barcodeView.decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
            statusView?.visibility = View.GONE
            viewFinder?.setLaserVisibility(false)
            viewFinder?.setMaskColor(Color.parseColor("#B8101012"))
        }
        root.addView(
            barcodeView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )

        val dp = { value: Int ->
            TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP,
                value.toFloat(),
                resources.displayMetrics,
            ).toInt()
        }

        // Top header bar
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#CC101012"))
            setPadding(dp(12), dp(42), dp(16), dp(14))
        }

        val closeBtn = TextView(this).apply {
            text = "✕"
            setTextColor(Color.parseColor("#F5F3EE"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            gravity = Gravity.CENTER
            val size = dp(40)
            layoutParams = LinearLayout.LayoutParams(size, size)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#2A2A2E"))
            }
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }

        val title = TextView(this).apply {
            text = "Scan QR Code"
            setTextColor(Color.parseColor("#F5F3EE"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(14), 0, 0, 0)
        }

        topBar.addView(closeBtn)
        topBar.addView(title)
        root.addView(
            topBar,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP,
            ),
        )

        // Bottom hint pill
        val hint = TextView(this).apply {
            text = "Point at a pairing or Jam QR code"
            setTextColor(Color.parseColor("#F5F3EE"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            gravity = Gravity.CENTER
            setPadding(dp(18), dp(10), dp(18), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(999).toFloat()
                setColor(Color.parseColor("#DD17171A"))
                setStroke(dp(1), Color.parseColor("#66A3C4A8"))
            }
        }
        val hintLp = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL,
        ).apply {
            bottomMargin = dp(48)
        }
        root.addView(hint, hintLp)

        setContentView(root)

        barcodeView.decodeSingle(object : BarcodeCallback {
            override fun barcodeResult(result: BarcodeResult?) {
                val text = result?.text?.trim()
                if (handled || text.isNullOrEmpty()) return
                handled = true
                barcodeView.pause()
                setResult(RESULT_OK, Intent().putExtra(EXTRA_QR_TEXT, text))
                finish()
            }
        })
    }

    override fun onResume() {
        super.onResume()
        if (!handled) {
            barcodeView.resume()
        }
    }

    override fun onPause() {
        barcodeView.pause()
        super.onPause()
    }

    companion object {
        const val EXTRA_QR_TEXT = "qr_text"
    }
}
