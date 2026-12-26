import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom

import cats.effect.{Resource, Sync}

import org.bouncycastle.crypto.generators.Argon2BytesGenerator
import org.bouncycastle.crypto.params.Argon2Parameters
import org.bouncycastle.util.encoders.{DecoderException, Hex}

trait Hashing[F[_]] {

  def hash(value: String): F[String]
  def verify(value: String, hashed: String): F[Boolean]

}

final class LiveHashing[F[_]: Sync] private (random: SecureRandom) extends Hashing[F] {

  import LiveHashing.*

  // Argon2 takes tens of milliseconds of CPU by design: on the blocking pool,
  // so it can't stall the compute threads.
  override def hash(value: String): F[String] = Sync[F].blocking {
    val salt = new Array[Byte](SaltLength)
    random.nextBytes(salt)
    // TODO: store the parameters with the hash (the PHC string format), so
    // they can be raised later without breaking existing hashes.
    Hex.toHexString(salt) + ":" + Hex.toHexString(argon2(value, salt))
  }

  /**
    * False for a wrong value, and for a stored hash that isn't one of ours.
    */
  override def verify(value: String, hashed: String): F[Boolean] = Sync[F].blocking {
    hashed.split(':') match {
      case Array(saltHex, hashHex) =>
        try {
          val salt       = Hex.decode(saltHex)
          val storedHash = Hex.decode(hashHex)
          // Constant time: sameElements stops at the first differing byte,
          // which tells an attacker how much of a guess was right.
          salt.length == SaltLength && storedHash.length == HashLength &&
          MessageDigest.isEqual(argon2(value, salt), storedHash)
        } catch {
          case _: DecoderException => false
        }
      case _ => false
    }
  }

  private def argon2(value: String, salt: Array[Byte]): Array[Byte] = {
    val params = Argon2Parameters
      .Builder(Argon2Parameters.ARGON2_id)
      .withVersion(Argon2Parameters.ARGON2_VERSION_13)
      .withSalt(salt)
      .withMemoryAsKB(MemoryKiB)
      .withIterations(Iterations)
      .withParallelism(Parallelism)
      .build()
    val generator = Argon2BytesGenerator()
    generator.init(params)
    val out = new Array[Byte](HashLength)
    generator.generateBytes(value.getBytes(StandardCharsets.UTF_8), out, 0, out.length): Unit
    out
  }

}

object LiveHashing {

  // inline val: compile-time constants, folded into the code that uses them.
  private inline val MemoryKiB   = 15 * 1024 // 15 MiB
  private inline val Iterations  = 2
  private inline val Parallelism = 1
  private inline val HashLength  = 64
  private inline val SaltLength  = 16

  def apply[F[_]: Sync]: Resource[F, Hashing[F]] =
    Resource.eval(Sync[F].delay(new LiveHashing[F](SecureRandom())))

}
