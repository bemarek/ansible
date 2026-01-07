# Ansible Role: iptables-custom

## Bezpieczeństwo
Rola realizuje mechanizm **SAFE FLUSH**:
1. Ustawia polityki INPUT/FORWARD/OUTPUT na `ACCEPT`.
2. Czyści wszystkie reguły (Flush).
3. Aplikuje nowe reguły (Base + Virtual Networks).
4. Na samym końcu zmienia polityki na `DROP`.

To zapobiega utracie połączenia SSH w trakcie rekonfiguracji.
