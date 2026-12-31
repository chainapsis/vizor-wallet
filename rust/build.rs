fn main() {
    // zcashlabs/lightwallet-protocol #6 at 011bac6b5bc3e4ffc9a207d910601c330cc67542.
    tonic_prost_build::configure()
        .build_server(false)
        .compile_protos(&["compact-proto/service.proto"], &["compact-proto"])
        .unwrap();
}
