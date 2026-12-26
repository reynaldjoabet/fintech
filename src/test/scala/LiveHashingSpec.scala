import cats.effect.unsafe.implicits.global
import cats.effect.IO

import munit.FunSuite

class LiveHashingSpec extends FunSuite {

  private def withHashing[A](f: Hashing[IO] => IO[A]): A =
    LiveHashing[IO].use(f).unsafeRunSync()

  test("a value verifies against its own hash") {
    assert(withHashing(h => h.hash("secret").flatMap(h.verify("secret", _))))
  }

  test("a different value is refused") {
    assert(!withHashing(h => h.hash("secret").flatMap(h.verify("Secret", _))))
  }

  test("the same value hashes differently each time") {
    val (a, b) = withHashing(h => h.hash("secret").both(h.hash("secret")))
    assertNotEquals(a, b)
  }

  test("a stored hash that isn't one of ours is refused, not an error") {
    List("", "nocolon", "zz:zz", "00:00", "a:b:c").foreach { stored =>
      assert(!withHashing(_.verify("secret", stored)), clue(stored))
    }
  }

}
