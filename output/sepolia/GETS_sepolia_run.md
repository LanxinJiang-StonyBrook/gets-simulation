# GETSLedger on Sepolia

Contract: [0xE22d9cB1d1262C50f7157c95DCBBA939D272e55A](https://sepolia.etherscan.io/address/0xE22d9cB1d1262C50f7157c95DCBBA939D272e55A)

| Step | Outcome | Block | Transaction |
|---|---|---|---|
| Deploy GETSLedger | ok | 11913619 | [0x2b897c11…](https://sepolia.etherscan.io/tx/0x2b897c112448751e9f7a3e276669d33467193fca29ddad68f42804cc9c28017e) |
| Fund the EVC account (0.0003 test ETH) | ok | 11913632 | [0xfda51da4…](https://sepolia.etherscan.io/tx/0xfda51da4ce0d2aeb517b1ef0efc90f2b23c2928d2bceed5cb3f69f2387ddb5b1) |
| Fund the MILL_B account (0.0002 test ETH) | ok | 11913633 | [0x903b6ed9…](https://sepolia.etherscan.io/tx/0x903b6ed986240ae6b0ecbaf9eb101b77555b4db62b35151a0f71b7be79079898) |
| Fund the AUDITOR account (0.0001 test ETH) | ok | 11913634 | [0x8ddc3ed2…](https://sepolia.etherscan.io/tx/0x8ddc3ed207971340c567513014564e601aaf8b18219063c2714c448eedf787ff) |
| Fund the OUTSIDER account (0.0000 test ETH) | ok | 11913635 | [0x3f2200d0…](https://sepolia.etherscan.io/tx/0x3f2200d0e5eff3368b48ad163a0731ae64457fdae4d116c80b608fa8408db6e0) |
| Register company: EV Company (EVC) | CompanyRegistered | 11913636 | [0x7c3d2a54…](https://sepolia.etherscan.io/tx/0x7c3d2a54b32caa85fbe4bc787841a85b67b71665e7120654b0665020679859f5) |
| Register company: Steel Mill B | CompanyRegistered | 11913637 | [0x93f175c8…](https://sepolia.etherscan.io/tx/0x93f175c8523258a4c7cafff535ca10b49c7e56ec09f55ce2c51390a48351a109) |
| Register company: Assurance Provider | CompanyRegistered | 11913638 | [0xa0bb76f2…](https://sepolia.etherscan.io/tx/0xa0bb76f29d6848253edcdd6b67c697e4d5a404351f64da356c69e9cade40aae2) |
| Set the steel matching rule (±0.5%, close after 10 min) | FlowRuleSet | 11913639 | [0xb88f2498…](https://sepolia.etherscan.io/tx/0xb88f2498f7569b0a82f68ce560de6822a0c0015c3c5123c40011688bc9f95c74) |
| Register device: MILL-B/WB-01 | DeviceRegistered | 11913640 | [0xc71fcf9f…](https://sepolia.etherscan.io/tx/0xc71fcf9f1ff5bea00343a465f50c212c1113ba2dbcfbf0a5a58f213949e30fb1) |
| Register device: EVC/TS-01 | DeviceRegistered | 11913641 | [0xf8942a14…](https://sepolia.etherscan.io/tx/0xf8942a148e6979837ca4d5b42af576a5112119c19bf131e967447e51aeb40501) |
| Register device: EVC/LC-01 | DeviceRegistered | 11913642 | [0xbf2778af…](https://sepolia.etherscan.io/tx/0xbf2778af00885fd7997a9a8e29cd6bb88dc01259958d5ffad4558fe717b0a95c) |
| Mill B dispatches truck SEP-MB-0001 (21.35 t) | RecordAccepted | 11913643 | [0xf74a94f4…](https://sepolia.etherscan.io/tx/0xf74a94f46ef07789f44138a010b2f7871bea551aa7f5cf5ec22a2df2948c863b) |
| EVC receives SEP-MB-0001 (47,080 lb): matched | Matched, RecordAccepted | 11913644 | [0x181bc972…](https://sepolia.etherscan.io/tx/0x181bc972e34e628283f051b844cd6553833b7f786fa5facefe2dab1b64a212be) |
| Mill B dispatches truck SEP-MB-0002 (21.13 t) | RecordAccepted | 11913645 | [0xf2c3b086…](https://sepolia.etherscan.io/tx/0xf2c3b086ee163ab87a7768bb8e5b89fd7300d1cd74f8745c36e463d28e204368) |
| EVC receives SEP-MB-0002 with a hand-keyed tare: mismatch | Mismatch, RecordAccepted | 11913646 | [0x2db54029…](https://sepolia.etherscan.io/tx/0x2db54029cff449b61566469bc2202e19d71dd008434c3b4b7588f47e782d53dc) |
| Mill B weighbridge reports kg as tonnes (21,200 t): range warning | RangeWarning, RecordAccepted | 11913647 | [0x2be52043…](https://sepolia.etherscan.io/tx/0x2be520433fc9fb72d752a3551fd7c303175c4e221ce25e1c407ca5762af32c99) |
| EVC receives SEP-MB-0003 (46,720 lb) | Mismatch, RecordAccepted | 11913648 | [0xb485b4a4…](https://sepolia.etherscan.io/tx/0xb485b4a49938e11c399bad973133e5128fb8f437674badc41c85f6dbab6e2ab8) |
| Mill B dispatches SEP-MB-0005 (21.30 t), never received | RecordAccepted | 11913649 | [0x20fb4ca5…](https://sepolia.etherscan.io/tx/0x20fb4ca5527f4f5ec47c877c025240cd63f653d0880a031ec0f4ee6f8cb48ac0) |
| An unregistered account posts a receipt: rejected | UNAUTHORIZED_SENDER | 11913650 | [0x23d85434…](https://sepolia.etherscan.io/tx/0x23d85434e7e8ca9162881fe511589f91b5cdb557ebbd5d08a583e0e014f603f1) |
| EVC's gateway lowers a signed value by 3%: rejected | INVALID_SIGNATURE | 11913651 | [0x22b2a28c…](https://sepolia.etherscan.io/tx/0x22b2a28ca4222ff630b6374c0592680a0bd9ff0ff1d1a2af6943d331f478e80e) |
| EVC resends SEP-MB-0001: rejected as a duplicate | DUPLICATE | 11913652 | [0x1db2c73e…](https://sepolia.etherscan.io/tx/0x1db2c73e22b00669ad133a524535aff33cac06536915ad795bf54e9f0bfdea32) |
| EVC posts from an unregistered scale: rejected | UNREGISTERED_DEVICE | 11913653 | [0x49d88342…](https://sepolia.etherscan.io/tx/0x49d88342131c3f8a3b166ff8c34a306fb625d81a295ff6942017ff1a019d47c5) |
| Set the pack line's upload schedule (2 periods of 10 min) | ScheduleSet | 11913654 | [0xe736a831…](https://sepolia.etherscan.io/tx/0xe736a8318baa45d00f29f82405ebfcc679300f3baf2eb1c723dfd09c18703e05) |
| Pack line uploads period 1 on time (3,021.8 kg): no rule fires | RecordAccepted | 11913656 | [0x95e16913…](https://sepolia.etherscan.io/tx/0x95e169131190e1fca0bc534855e25001a8a49c1e77d0e525dda260fe652ff3f6) |
| Auditor flags the pack-line record from the balance | AuditFlagged | 11913657 | [0xf28e59b9…](https://sepolia.etherscan.io/tx/0xf28e59b9a93fd2e11b924010606f084259d7012a57bf88903373df2191a32df0) |
| Auditor corrects it (reported mass / 0.97) | Resolved | 11913658 | [0x262162ef…](https://sepolia.etherscan.io/tx/0x262162eff93d2a72fb5c77f8cad72f0ad73e67b87c8108dccf9c4c940781de41) |
| Auditor accepts the re-weighed 46,540 lb for SEP-MB-0002 | Resolved | 11913659 | [0xdc60afe0…](https://sepolia.etherscan.io/tx/0xdc60afe0447330f48d6ea52077482e097340e8e4a68cd9eecdeacb66c6b505b9) |
| Auditor confirms Mill B's value for SEP-MB-0002 | Resolved | 11913660 | [0x541aa526…](https://sepolia.etherscan.io/tx/0x541aa5268080b477d4263319268e3db73136321c2b587872fb63e4cd3edeb1cf) |
| Auditor corrects SEP-MB-0003 to 21.20 t | Resolved | 11913661 | [0xe3cbca2f…](https://sepolia.etherscan.io/tx/0xe3cbca2f93a4f22dfaa625afe80b81277c7dc3076c04d9c304370d674e73bd0a) |
| Auditor confirms EVC's value for SEP-MB-0003 | Resolved | 11913662 | [0x3b74df1f…](https://sepolia.etherscan.io/tx/0x3b74df1f5fb798c1a7f06166fc881b1bdcbf310648dbf7caedf616b8e133b692) |
| Anyone closes SEP-MB-0005: incomplete | Incomplete | 11913747 | [0x36d8ebbe…](https://sepolia.etherscan.io/tx/0x36d8ebbeb2b49062140e5d3d599952d1a305c7f4a69e7a67857f23f2865ae800) |
| Auditor records SEP-MB-0005 as not delivered (0 kg) | Resolved | 11913748 | [0xb7972c85…](https://sepolia.etherscan.io/tx/0xb7972c859eef3469efd0d656eb02907801a9f3010954cecca18a2724c470a6cc) |
| Anyone flags pack-line period 2 as missing | PeriodMissing | 11913749 | [0x406e2d9b…](https://sepolia.etherscan.io/tx/0x406e2d9b4d0bb1e961d7fc2bcc2543eec88f2f2d4ace05beac1ff7eb0e3c21e3) |
| Gateway resends period 2 from the device buffer: late | LateWarning, RecordAccepted | 11913750 | [0x570babbe…](https://sepolia.etherscan.io/tx/0x570babbed4709a1f880430ba93ed8c8adf6311f4a50fde55f1f66a16b9ad00e1) |
| Auditor accepts the late upload | Resolved | 11913751 | [0x38bb7424…](https://sepolia.etherscan.io/tx/0x38bb74246ad61faa7125734a954154b075a9d74cd42c4ef9f0049e85085af84b) |
| Auditor closes the missing period | MissingResolved | 11913752 | [0x405f5b27…](https://sepolia.etherscan.io/tx/0x405f5b27945445a2f5bf8d73d15413c58d8dd3f9dccdb98b6d89792eb0611e5d) |
