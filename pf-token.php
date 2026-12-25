<?php
require '/var/www/html/vendor/autoload.php'; $app=require '/var/www/html/bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
try { app(Laravel\Passport\ClientRepository::class)->createPersonalAccessGrantClient('lab','users'); } catch (Throwable $e) { fwrite(STDERR,$e->getMessage()."\n"); app(Laravel\Passport\ClientRepository::class)->createPersonalAccessClient(null,'lab','https://pixelfed.test'); }
$u=App\Models\User::whereUsername($argv[1])->first();
echo $u->createToken('lab',['read','write','follow','push'])->accessToken;
