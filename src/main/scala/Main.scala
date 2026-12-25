package example

import finicity.models.*

object Main extends Greeting {

  val account = CustomerAccount(
    id = "123",
    number = "456",
    accountNumberDisplay = "456",
    name = "My Account",
    balance = Some(1000.0),
    `type` = "Checking",
    status = "Active",
    customerId = "789",
    institutionId = "101112",
    createdDate = 1625097600L,
    currency = "USD",
    institutionLoginId = 131415,
    displayPosition = Some(1)
  )

}

@main def runMain(): Unit = println(Main.greeting)
