fx_version 'cerulean'
game 'rdr3'
lua54 'yes'
rdr3_warning 'I acknowledge that this is a prerelease build of RedM, and I am aware my resources *will* become incompatible once RedM ships.'

name 'tg-horselook'
description 'Shows each moved Gum horse with its old Gum look on top of the Sire horse, part by part'
version '2.0.5.2'

shared_script 'config.lua'

client_scripts {
    'marker.lua',
    'client.lua'
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server.lua'
}

mysql_option 'return_callback_errors'

files {
    'data/looks.json',
    'data/groups.json',
    'data/ids.json'
}
