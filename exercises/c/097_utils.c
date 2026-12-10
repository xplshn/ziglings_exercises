struct Pair {
    int a;
    int b;
};

/// We declare a function we don't define here! We just hope that it
/// is defined *somewhere*. In our case, we wrote it in Zig.
extern int just_sub(struct Pair pair);

int add_then_sub(const struct Pair pair, const int third) {
    struct Pair res;
    res.a = pair.a + pair.b;
    res.b = third;
    return just_sub(res);
}
