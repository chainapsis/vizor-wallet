fn main() {
    // zcashlabs/lightwallet-protocol #6 at b16362bf49d7ff0c913be866a82a0392d96fc374.
    tonic_prost_build::configure()
        .build_server(false)
        .compile_protos(&["compact-proto/service.proto"], &["compact-proto"])
        .unwrap();
}
