addSbtPlugin("org.openapitools" % "sbt-openapi-generator" % "7.29.0")

// Packaging / Docker
addSbtPlugin("com.github.sbt" % "sbt-native-packager" % "1.13.0")
// Fat JAR
addSbtPlugin("com.eed3si9n" % "sbt-assembly" % "2.5.0")
// Formatting & lint
addSbtPlugin("org.scalameta" % "sbt-scalafmt" % "2.6.2")

// Coverage
addSbtPlugin("org.scoverage" % "sbt-scoverage" % "2.4.5")
// addSbtPlugin("com.github.sbt" % "sbt-ci-release" % "1.12.0")

addSbtPlugin("com.timushev.sbt" % "sbt-updates" % "0.7.1")
