{
  runCommand,
  zip,
  nodejs,
}:
runCommand "komari-network-quality-plugin-0.2.0.zip"
  {
    nativeBuildInputs = [
      zip
      nodejs
    ];
  }
  ''
    mkdir -p plugin/public plugin/admin
    install -m644 ${./assets/komari-plugin.json} plugin/komari-plugin.json
    install -m644 ${./assets/script.js} plugin/script.js
    install -m644 ${./assets/model.js} plugin/model.js
    install -m644 ${./assets/queue.js} plugin/queue.js
    install -m644 ${./assets/store.js} plugin/store.js
    install -m644 ${./assets/registry.json} plugin/registry.json
    cp -r ${./assets/public}/. plugin/public/
    cp -r ${./assets/admin}/. plugin/admin/
    cp ${./tests.test.js} plugin/tests.test.js
    KOMARI_NQ_ASSETS=plugin node --test plugin/tests.test.js
    rm plugin/tests.test.js
    cd plugin
    zip -qr "$out" .
  ''
