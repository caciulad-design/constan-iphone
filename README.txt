CONSTAN pentru iPhone

Proiect iOS cu pictogramă proprie și interfața CONSTAN într-o fereastră WebKit.
Aplicația folosește conexiunea HTTPS la app.constan.ro. Datele și conturile se gestionează pe server.
Cerință minimă configurată în proiect: iOS 16.

Pe Mac, dezarhivează pachetul și deschide CONSTAN.xcodeproj în Xcode.
În Signing & Capabilities alege echipa Apple și confirmă identificatorul aplicației.
Pentru o probă, selectează iPhone-ul în Xcode și rulează aplicația.
Pentru distribuire către alți utilizatori, arhivează versiunea semnată și folosește TestFlight.
Verifică pe iPhone autentificarea, afișarea documentelor și acțiunile din registre înainte de distribuire.

Fără Mac propriu, proiectul poate fi compilat pe macOS în Codemagic. Configurarea inclusă construiește pentru simulator, fără semnare. Pentru instalarea pe iPhone prin TestFlight trebuie configurată separat semnarea cu Apple Developer Program și App Store Connect.