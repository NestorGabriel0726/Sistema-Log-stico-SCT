package com.projeto_nestor.transport_logistics

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    // I10: conditioned Keystore bridge only. No Firebase / auto push.
    FidProofKeystoreChannel.register(flutterEngine, applicationContext)
  }
}
