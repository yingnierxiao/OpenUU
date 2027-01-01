package ren.onekb.openuu

import android.app.Activity
import android.app.AlertDialog
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.text.InputFilter
import android.text.InputType
import android.view.View
import android.view.WindowManager
import android.widget.EditText
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject
import android.util.Base64
import android.util.Log

/** 远端系统密码仅由原生密码框和每次生物识别授权的 Keystore 密钥处理。 */
class HiLinkaRemoteCredentialVault(private val activity:Activity) {
    private var cancellation:CancellationSignal?=null
    private var dialog:AlertDialog?=null
    private var secureInput:EditText?=null
    private var preview:HiLinkaCredentialPreview?=null
    private var generation=0L
    private var secureWasSet=false
    private var securing=false
    private val main=Handler(Looper.getMainLooper())
    private var timeoutResult:((String)->Unit)?=null
    private val timeout=Runnable{val result=timeoutResult;cancel();result?.invoke("本次验证已超时，请点击验证并解锁重试")}

    /** 日志仅保留固定阶段和异常类型，不记录异常消息、密码或安全存储内容。 */
    private fun failed(stage:String,error:Exception,onResult:(String)->Unit) {
        Log.w("HiLinkaCredential",HiLinkaCredentialDiagnostic.failure(stage,error))
        if(Build.VERSION.SDK_INT>=33) {
            val cause=generateSequence<Throwable>(error){it.cause}.take(8).filterIsInstance<android.security.KeyStoreException>().firstOrNull()
            if(cause!=null)Log.w("HiLinkaCredential","stage=$stage keystore_code=${cause.numericErrorCode} auth_required=${cause.requiresUserAuthentication()} transient=${cause.isTransientFailure} system=${cause.isSystemError} retry=${cause.retryPolicy}")
        }
        onResult(if(stage=="deliver")"解锁请求发送失败，请重新连接后重试" else "受保护密码处理失败，请重试验证")
    }

    /** 凭据名称只使用公开身份摘要，不使用可变 IP 或设备名称。 */
    private fun identifier(scope:String)=MessageDigest.getInstance("SHA-256").digest(scope.toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it)}
    /** 密文写入禁止备份目录，复制文件到另一台手机也不能解密。 */
    private fun file(scope:String)=File(activity.noBackupFilesDir,"remote-credential-"+identifier(scope)+".json")
    /** 只返回是否保存，绝不把密文或明文放入状态快照。 */
    fun saved(scope:String)=file(scope).isFile
    /** 用户明确删除时同时删除密文和 Keystore 项。 */
    fun forget(scope:String){cancel();file(scope).delete();val store=KeyStore.getInstance("AndroidKeyStore").apply{load(null)};store.deleteEntry("hilinka.remote."+identifier(scope))}

    /** 每次保存或使用都绑定 Cipher 验证；不降级为设备 PIN 或普通应用弹窗。 */
    fun authenticate(scope:String,valid:()->Boolean,onSecret:(ByteArray)->Unit,onResult:(String)->Unit) {
        cancel()
        if(Build.VERSION.SDK_INT<30){onResult("此系统版本不支持受保护的远端密码解锁");return}
        val manager=activity.getSystemService(BiometricManager::class.java)
        if(manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)!=BiometricManager.BIOMETRIC_SUCCESS){onResult("请先在手机系统设置中录入可用的指纹或面容");return}
        if(!valid()){onResult("远端锁屏授权已变化");return}
        val token=generation
        timeoutResult=onResult
        secureWasSet=activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE!=0
        securing=true;activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        main.postDelayed(timeout,28_000)
        if(saved(scope)){
            authorize(scope,null,token,valid,onSecret,onResult)
        }else{
            val field=EditText(activity).apply {
                inputType=InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                hint="远端系统登录密码";filters=arrayOf(InputFilter.LengthFilter(512));isLongClickable=false
                importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
                imeOptions=android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            }
            secureInput=field
            dialog=AlertDialog.Builder(activity).setTitle("保存此设备的系统密码").setMessage("密码仅加密保存在本机，每次使用均需生物识别；更换目标或账号后不可共用。")
                .setView(field).setNegativeButton("取消"){_,_->field.text.clear();cancel();onResult("已取消保存")}
                .setPositiveButton("验证并保存",null).create().also { prompt->
                    prompt.setCanceledOnTouchOutside(false)
                    prompt.setOnCancelListener{field.text.clear();cancel();onResult("已取消保存")}
                    prompt.setOnShowListener{prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                        if(field.text.isNullOrEmpty())return@setOnClickListener
                        val bytes=field.text.toString().toByteArray(Charsets.UTF_8);field.text.clear();prompt.dismiss();dialog=null
                        if(!valid()||token!=generation){bytes.fill(0);cancel();onResult("远端锁屏授权已变化，请重新验证");return@setOnClickListener}
                        authorize(scope,bytes,token,valid,onSecret,onResult)
                    }}
                    prompt.show()
                    prompt.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
        }
    }

    /** 认证成功后再次检查目标、连接代际及单次挑战，明文使用后立即清零缓冲。 */
    private fun authorize(scope:String,initial:ByteArray?,token:Long,valid:()->Boolean,onSecret:(ByteArray)->Unit,onResult:(String)->Unit) {
        if(Build.VERSION.SDK_INT<30){initial?.fill(0);cancel();return}
        var stage="open_keystore"
        try {
            val alias="hilinka.remote."+identifier(scope)
            val store=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
            stage="create_cipher"
            val cipher=Cipher.getInstance("AES/GCM/NoPadding")
            if(initial!=null){
                // 首次保存使用新的随机 IV，密钥限定当前生物识别集合且每次操作均要求授权。
                stage="create_key"
                val generator=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
                generator.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256)
                    .setUserAuthenticationRequired(true).setUserAuthenticationParameters(0,KeyProperties.AUTH_BIOMETRIC_STRONG)
                    .setInvalidatedByBiometricEnrollment(true).build())
                val key=generator.generateKey()
                stage="init_encrypt"
                cipher.init(Cipher.ENCRYPT_MODE,key)
            }else{
                stage="read_record"
                val data=JSONObject(file(scope).readText(Charsets.UTF_8));val iv=Base64.decode(data.getString("iv"),Base64.NO_WRAP)
                stage="load_key"
                val key=store.getKey(alias,null) as? SecretKey?:error("失效")
                stage="init_decrypt"
                cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,iv))
            }
            cancellation=CancellationSignal()
            val prompt=BiometricPrompt.Builder(activity).setTitle(if(initial==null)"验证后解锁远端" else "验证并加密保存密码")
                .setSubtitle("仅用于当前已配对设备和登录用户")
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButton("取消",activity.mainExecutor){_,_->initial?.fill(0);cancel();onResult("已取消生物识别")}.build()
            stage="start_biometric"
            prompt.authenticate(BiometricPrompt.CryptoObject(cipher),cancellation!!,activity.mainExecutor,object:BiometricPrompt.AuthenticationCallback(){
                override fun onAuthenticationSucceeded(result:BiometricPrompt.AuthenticationResult){
                    var secret:ByteArray?=initial
                    var completion="validate_authorization"
                    try {
                        if(token!=generation||!valid()){onResult("远端锁屏授权已变化，请重新验证");return}
                        val authenticated=result.cryptoObject?.cipher?:error("未授权")
                        // 每次操作都要求生物识别的密钥，AAD 更新也必须在系统认证成功后进行。
                        // 提前 updateAAD 会让 KeyStore 缓存未授权异常，认证后 doFinal 仍然失败。
                        completion="bind_scope"
                        authenticated.updateAAD(scope.toByteArray(Charsets.UTF_8))
                        if(initial!=null){
                            completion="encrypt"
                            val encrypted=authenticated.doFinal(initial)
                            if(!valid()){onResult("远端锁屏授权已变化，请重新验证");return}
                            completion="write_record"
                            val record=JSONObject().put("iv",Base64.encodeToString(authenticated.iv,Base64.NO_WRAP)).put("data",Base64.encodeToString(encrypted,Base64.NO_WRAP))
                            val output=file(scope);val temporary=File(output.path+".tmp");temporary.writeText(record.toString(),Charsets.UTF_8)
                            check(temporary.renameTo(output)){"保存失败"}
                        }else{
                            completion="read_ciphertext"
                            val data=JSONObject(file(scope).readText(Charsets.UTF_8))
                            completion="decrypt"
                            secret=authenticated.doFinal(Base64.decode(data.getString("data"),Base64.NO_WRAP))
                        }
                        if(token==generation&&valid())secret?.let {
                            completion="deliver"
                            // 核对的是本次解密后的实际发送字节；片段仅留在禁止截图的本地窗口。
                            preview=HiLinkaCredentialPreview(activity,it.copyOf()).also { confirmation ->
                                confirmation.show({token==generation&&valid()},{value->
                                    try {
                                        onSecret(value)
                                        Log.i("HiLinkaCredential","stage=deliver outcome=completed")
                                    } catch(error:Exception) { failed("deliver",error,onResult) }
                                },{message->if(token==generation){cancel();if(message!=null)onResult(message)}})
                            }
                        }
                    }catch(error:Exception){failed(completion,error,onResult)}
                    finally{secret?.fill(0);initial?.fill(0);if(token==generation&&preview==null)cancel()}
                }
                override fun onAuthenticationError(code:Int,message:CharSequence){initial?.fill(0);if(token==generation){Log.i("HiLinkaCredential","stage=biometric outcome=cancelled code=$code");cancel();onResult("生物识别已取消或不可用")}}
            })
        }catch(error:Exception){initial?.fill(0);cancel();failed(stage,error,onResult)}
    }

    /** 会话切换、断开或超时取消系统验证，恢复此前的窗口保护状态。 */
    fun cancel(){val confirmation=preview;preview=null;confirmation?.close();timeoutResult=null;generation++;main.removeCallbacks(timeout);cancellation?.cancel();cancellation=null;secureInput?.text?.clear();secureInput=null;dialog?.dismiss();dialog=null;if(securing&&!secureWasSet)activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE);securing=false}
}
