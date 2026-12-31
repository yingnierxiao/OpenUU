package ren.onekb.openuu

/** 凭据诊断只暴露处理阶段和异常类型，禁止记录异常消息中的敏感数据。 */
object HiLinkaCredentialDiagnostic {
    fun failure(stage:String,error:Exception):String =
        "stage=$stage outcome=failed error=${error.javaClass.simpleName} cause=${error.cause?.javaClass?.simpleName?:"none"}"
}
